module server

import strings
import encoding.protobuf { put_varint, read_varint }
import modules.vfs { FileId }
import modules.lexer { Pattern }
import modules.project { CapturedFile, CapturedSources }
import modules.analysis { Symbol }
import modules.lsp { Location, SymbolDocument, SymbolInformation }
import modules.sequence { partition_point }
import modules.rpc { ArrayOutput, Payload, Request }
import modules.text { Position, Range }

interface SearchableSymbols {
	search(query &Pattern, mut items ArrayOutput) !
}

struct SymbolOptions {
mut:
	document  lsp.SymbolOptions
	workspace lsp.SymbolOptions
}

struct SymbolCatalog {
mut:
	entries map[string]&SymbolMemo
	bytes   uint
	budget  uint = 8 * 1024 * 1024
}

fn (mut c SymbolCatalog) remove(uri string) {
	memo := c.entries[uri] or { return }
	c.bytes -= memo.cache_cost()
	c.entries.delete(uri)
}

fn (mut c SymbolCatalog) retain(local []string) {
	for uri, _ in c.entries {
		slot := partition_point(local, uri,
			fn (a string, b string) bool { return a < b })
		if slot < local.len && local[slot] == uri { continue }
		c.remove(uri)
	}
}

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
	key   string
	names string
	data  []u8
	rows  []IndexedSymbol
}

fn (s &SymbolMemo) cache_cost() uint {
	rows := uint(s.rows.cap) * sizeof(IndexedSymbol)
	payload := uint(s.names.len) + uint(s.data.cap)
	return sizeof(SymbolMemo) + payload + rows
}

fn (s &SymbolMemo) name(slot int) string {
	start := if slot == 0 { 0 } else { s.rows[slot - 1].name_end }
	return s.names.substr_unsafe(start, s.rows[slot].name_end)
}

fn (s &SymbolMemo) search(query &Pattern, mut items ArrayOutput) ! {
	for slot, row in s.rows {
		name := s.name(slot)
		if !query.contains(name) { continue }
		detail := SymbolDetails.read(s.data, row.position)!
		parent := detail.parent - 1
		owner := if parent >= 0 { s.name(parent) } else { none }
		start := Position{detail.line, detail.column}
		end := Position{detail.end_line, detail.end_column}
		location := Location{s.key, Range{start, end}}
		items.write(SymbolInformation{name, detail.kind, location, owner})
	}
}

struct SymbolIndex {
	documents &Documents
	options   lsp.SymbolOptions
	captured  CapturedSources
mut:
	lines text.LineIndex
	rows  []IndexedSymbol
	data  []u8
	names strings.Builder
}

fn (mut s SymbolIndex) write(row Symbol) ! {
	range := s.lines.range(row.start, row.end, s.documents.encoding)!
	kind := s.options.kind(row.kind)
	s.names.write_string(row.name)
	s.rows << IndexedSymbol{s.names.len, s.data.len}
	start, end := range.start, range.end
	detail := SymbolDetails{
		kind:       kind
		parent:     row.parent + 1
		line:       start.line
		column:     start.character
		end_line:   end.line
		end_column: end.character
	}
	detail.append(mut s.data)
}

fn (mut s SymbolIndex) file(uri string) !SearchableSymbols {
	mut d := s.documents
	d.files.check()!
	id := d.store.id(uri) or { FileId(-1) }
	if d.store.is_open(id) {
		view := d.project_view(id)!
		outline := d.files.symbols(view)!
		return SymbolDocument{s.options, d.encoding, view, outline.items}
	}
	mut catalog := &d.symbols
	if cached := catalog.entries[uri] { return cached }
	file := s.captured[uri] or { CapturedFile{} }
	source := d.disk_source(uri, id, file.disk) or { return SymbolMemo{} }
	mut files := d.files
	s.lines.reset(source)
	files.disk_outline(uri, source, file.syntax, mut s)!
	value := &SymbolMemo{uri, s.names.str(), s.data, s.rows}
	s.rows = []
	s.data = []
	files.check()!
	cost := value.cache_cost()
	if catalog.bytes + cost <= catalog.budget {
		catalog.entries[uri] = value
		catalog.bytes += cost
	}
	return value
}

fn (d &Documents) disk_source(uri string, id FileId, captured ?string) !text.Source {
	if disk := d.store.disk(id) { return disk.Source }
	content := captured or { d.workspace_source.read(uri)! }
	return text.Source.new(content)
}

fn (mut s Session) document_symbols(request Request) !Payload {
	params := request.arguments[lsp.DocumentSymbolParams]()!
	view := s.documents.view(params.text_document.uri)!
	rows := s.documents.files.symbols(view)!.items
	encoding := s.documents.encoding
	report := SymbolDocument{s.symbols.document, encoding, view, rows}
	return report.encode()
}

fn (mut s Session) workspace_symbols(request Request) !Payload {
	params := request.arguments[lsp.WorkspaceSymbolParams]()!
	query := Pattern.folded(params.query)
	if s.symbols.workspace.is_empty() {
		return Payload.from([]SymbolInformation{})
	}
	read := s.documents.workspace()!
	mut index := SymbolIndex{
		documents: &s.documents
		options:   s.symbols.workspace
		captured:  read.files
	}
	mut items := ArrayOutput{}
	for uri in read.graph.local {
		file := index.file(uri)!
		file.search(query, mut items)!
	}
	return items.finish()
}

fn (mut s Session) prime_workspace() ! {
	mut d := &s.documents
	read := d.workspace()!
	mut cache := read.graph
	if d.symbols.budget == 0 || s.symbols.workspace.is_empty() {
		cache.warmed = cache.local.len
		return
	}
	mut index := SymbolIndex{
		documents: d
		options:   s.symbols.workspace
		captured:  read.files
	}
	for cache.warmed < cache.local.len {
		d.files.check()!
		uri := cache.local[cache.warmed]
		id := d.store.id(uri) or { FileId(-1) }
		if id !in d.lost && uri !in d.symbols.entries { index.file(uri)! }
		cache.warmed++
	}
}
