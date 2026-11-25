module server

import encoding.protobuf { put_varint, read_varint }
import modules.rpc { ArrayOutput }
import modules.sequence { partition_point }
import modules.task { Control }
import modules.storage { CacheEntry }
import modules.lsp { Location, SymbolInformation }
import modules.lexer { Pattern, SourceFilter, NameFragments }
import modules.text { Position, Range }
import modules.project { SourceInputs, SourceRoot }
import os

struct IndexedSymbol {
	name_end int
	position int
}

struct SymbolDetails {
	kind       int
	parent     int
	line       int
	column     int
	end_line   int
	end_column int
}

fn (detail SymbolDetails) append(mut data []u8) {
	$for field in SymbolDetails.fields {
		put_varint(mut data, u64(detail.$(field.name)))
	}
}

fn SymbolDetails.read(data []u8, position int) !SymbolDetails {
	mut pos := position
	mut detail := SymbolDetails{}
	$for field in SymbolDetails.fields {
		value, next := read_varint(data, pos)!
		detail.$(field.name) = int(value)
		pos = next
	}
	return detail
}

@[noinit]
struct SymbolMemo {
	key      string
	rows     []IndexedSymbol
	data     []u8
	names    string
	excluded string
}

fn (s &SymbolMemo) cache_cost() uint {
	labels := uint(s.names.len + s.excluded.len)
	rows := uint(s.rows.cap) * sizeof(IndexedSymbol)
	return sizeof(CacheEntry[SymbolMemo]) + labels + rows + uint(s.data.cap)
}

fn (s &SymbolMemo) name(slot int) string {
	start := if slot == 0 { 0 } else { s.rows[slot - 1].name_end }
	return s.names.substr_unsafe(start, s.rows[slot].name_end)
}

fn (s &SymbolMemo) search(query &Pattern, mut items ArrayOutput) ! {
	for slot, row in s.rows {
		name := s.name(slot)
		if !query.contains(name) {
			continue
		}
		detail := SymbolDetails.read(s.data, row.position)!
		parent := detail.parent - 1
		mut owner := ?string(none)
		if parent >= 0 {
			owner = s.name(parent)
		}
		start := Position{detail.line, detail.column}
		end := Position{detail.end_line, detail.end_column}
		location := Location{s.key, Range{start, end}}
		item := SymbolInformation{name, detail.kind, location, owner}
		items.write(item)
	}
}

struct FilteredFile {
	uri    string
	filter ?SourceFilter
}

fn FilteredFile.before_subtree(row FilteredFile, prefix string) bool {
	return row.uri < prefix || row.uri.starts_with(prefix)
}

type SourceCatalog = []FilteredFile

fn (c SourceCatalog) slot(uri string) int {
	return partition_point(c, uri, fn (row FilteredFile, key string) bool {
		return row.uri < key
	})
}

fn (mut c SourceCatalog) update(uri string, filter ?SourceFilter) {
	slot := c.slot(uri)
	exists := slot < c.len && c[slot].uri == uri
	if value := filter {
		row := FilteredFile{uri, value}
		if exists { c[slot] = row } else { c.insert(slot, row) }
	} else if exists {
		c.delete(slot)
	}
}

fn (files SourceCatalog) removed(directory string, selected map[string]bool,
	mut changes map[string]SourceUpdate) {
	prefix := directory + '/'
	mut slot := files.slot(prefix)
	for slot < files.len {
		uri := files[slot].uri
		if !uri.starts_with(prefix) { break }
		end := uri.index_after_('/', prefix.len)
		if end < 0 && uri !in selected { changes[uri] = .remove }
		slot++
		if end < 0 { continue }
		child := uri.substr_unsafe(0, end + 1)
		slot = partition_point(files, child, FilteredFile.before_subtree)
	}
}

fn (mut files SourceCatalog) index_file(source WorkspaceSource, uri string,
	control task.Control, mut scratch []u8) ! {
	filter := source.filter(uri, control, mut scratch) or {
		control.check()!
		if os.is_not_exist(err) { return }
		files << FilteredFile{uri, none}
		return
	}
	files << FilteredFile{uri, filter}
}

type SymbolReports = ReportCache[string, SymbolMemo]

struct SymbolCatalog {
	SymbolReports
mut:
	sources  SourceCatalog
	roots    []SourceRoot
	revision u64
}

fn (mut c SymbolCatalog) cached(uri string, query &Pattern) ?&SymbolMemo {
	mut outline := c.entries[uri] or { return none }
	if outline.value.excluded != '' && outline.value.excluded != query.text {
		c.remove(uri)
		return none
	}
	outline.touch()
	return &outline.value
}

fn (c &SymbolCatalog) contains(uri string) bool {
	slot := c.sources.slot(uri)
	return slot < c.sources.len && c.sources[slot].uri == uri
}

fn (c &SymbolCatalog) matching(query &NameFragments, control Control) ![]string {
	mut uris := []string{}
	for slot, row in c.sources {
		if control.checkpoint(slot) { return error('request cancelled') }
		filter := row.filter or { continue }
		if filter.may_contain(query) { uris << row.uri }
	}
	control.check()!
	return uris
}

fn (c &SymbolCatalog) project_roots(anchor string, inputs &SourceInputs) ![]string {
	mut uris := [anchor]
	mut previous := ''
	for slot, entry in c.sources {
		if inputs.control.checkpoint(slot) { return error('request cancelled') }
		slash := entry.uri.last_index_u8(`/`)
		if slash < 0 { continue }
		directory := entry.uri.substr_unsafe(0, slash)
		if directory == previous { continue }
		previous = directory
		uris << entry.uri
	}
	for uri, _ in inputs.overlays {
		if c.roots.any(it.contains(uri)) { uris << uri }
	}
	return uris
}
