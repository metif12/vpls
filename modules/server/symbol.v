module server

import strings
import modules.vfs { FileId, SourceFiles, View }
import modules.lexer { Pattern }
import modules.project { CapturedFile }
import modules.analysis { OutlineSource, Symbol }
import modules.task { Control }
import modules.lsp {
	InputRange,
	Location,
	SymbolAnchor,
	SymbolDocument,
	SymbolInformation,
	SymbolLabel,
	SymbolLocation,
	WorkspaceSymbol,
}
import modules.rpc { ArrayOutput, Fault, Payload }
import modules.text { ContentStamp, Position, PositionCursor, Range }

struct WorkspaceSymbolSearch {
	Pattern
	Control
mut:
	items ArrayOutput
}

interface IndexedSymbols {
	search(mut query WorkspaceSymbolSearch) !
	resolve(label SymbolLabel, anchor SymbolAnchor) !Range
}

struct FileSymbols[T] {
	uri   string
	stamp ContentStamp
mut:
	data T
}

struct CachedSymbols {
	uri  string
	data IndexedSymbols
	cost uint
}

struct SymbolCatalog {
mut:
	options  lsp.SymbolOptions
	deferred bool
	entries  SourceFiles[CachedSymbols]
	bytes    uint
	budget   uint = 8 * 1024 * 1024
}

fn (mut c SymbolCatalog) remove(uri string) {
	memo := c.entries.take(uri) or { return }
	c.bytes -= memo.cost
}

fn (mut c SymbolCatalog) retain[T](sources T) {
	for entry in c.entries.prune(sources) { c.bytes -= entry.cost }
}

struct SymbolRow[T] {
	name_end T
	parent   T
	kind     T
	line     T
	column   T
	end_line T
	end_col  T
}

struct SymbolTable[T] {
	names string
	rows  []SymbolRow[T]
}

@[inline]
fn (t &SymbolTable[T]) name(slot int) string {
	start := if slot == 0 { 0 } else { int(t.rows[slot - 1].name_end) }
	return t.names.substr_unsafe(start, int(t.rows[slot].name_end))
}

fn (t &SymbolTable[T]) label(slot int) SymbolLabel {
	row := t.rows[slot]
	parent := int(row.parent) - 1
	owner := if parent >= 0 { t.name(parent) } else { none }
	return SymbolLabel{t.name(slot), int(row.kind), owner}
}

fn (t &SymbolTable[T]) range_at(slot int) !Range {
	row := t.rows[slot]
	start := Position{int(row.line), int(row.column)}
	end := Position{int(row.end_line), int(row.end_col)}
	return Range{start, end}
}

fn (f &FileSymbols[T]) search(mut query WorkspaceSymbolSearch) ! {
	mut file := *f
	for slot in 0 .. file.data.rows.len {
		if query.checkpoint(slot) { return request_cancelled }
		if !query.contains(file.data.name(slot)) { continue }
		file.write(slot, mut query.items)!
	}
}

fn (mut f FileSymbols[T]) write(slot int, mut items ArrayOutput) ! {
	label := f.data.label(slot)
	if f.stamp == '' {
		location := Location{f.uri, f.data.range_at(slot)!}
		items.write(SymbolInformation{label, location})
		return
	}
	location := SymbolLocation[Range]{ uri: f.uri }
	anchor := SymbolAnchor{slot, f.stamp}
	items.write(WorkspaceSymbol[Range]{label, location, anchor, none})
}

const invalid_symbol = Fault{.invalid_params, 'invalid workspace symbol'}
const stale_symbol = Fault{.content_modified, 'workspace symbol changed'}

fn (f &FileSymbols[T]) resolve(label SymbolLabel,
	anchor SymbolAnchor) !Range {
	if f.stamp != anchor.stamp { return stale_symbol }
	slot := anchor.slot
	if slot >= f.data.rows.len { return invalid_symbol }
	if f.data.label(slot) != label { return invalid_symbol }
	mut data := f.data
	return data.range_at(slot)
}

struct SymbolBuilder[T] {
	options lsp.SymbolOptions
mut:
	cursor PositionCursor
	names  strings.Builder
	rows   []SymbolRow[T]
}

fn (mut b SymbolBuilder[T]) write(row Symbol) ! {
	b.names.write_string(row.name)
	range := b.cursor.range_at(row.start, row.end)!
	kind := b.options.kind(row.kind)
	b.rows << SymbolRow[T]{
		name_end: T(b.names.len)
		parent:   T(row.parent + 1)
		kind:     T(kind)
		line:     T(range.start.line)
		column:   T(range.start.character)
		end_line: T(range.end.line)
		end_col:  T(range.end.character)
	}
}

fn (mut d Documents) index_symbols[T](input OutlineSource) !CachedSymbols {
	cursor := input.text.cursor(d.encoding)
	options := d.symbols.options
	mut builder := SymbolBuilder[T]{ options: options, cursor: cursor }
	d.files.disk_outline(input, mut builder)!
	mut stamp := ContentStamp('')
	if d.symbols.deferred { stamp = ContentStamp.new(input.text.content) }
	table := SymbolTable[T]{builder.names.str(), builder.rows}
	file := &FileSymbols[SymbolTable[T]]{input.uri, stamp, table}
	storage := uint(builder.rows.cap) * sizeof(SymbolRow[T])
	bytes := uint(table.names.len + stamp.len) + storage
	return CachedSymbols{input.uri, file, sizeof(*file) + bytes}
}

fn (read &WorkspaceRead) symbols(uri string) !IndexedSymbols {
	mut d := read.documents
	d.files.poll(0)!
	id := d.store.id(uri) or { FileId(-1) }
	mut catalog := &d.symbols
	if d.store.is_open(id) {
		view := d.project_view(id)!
		rows := d.files.symbols(view)!.items
		cursor := view.text.cursor(d.encoding)
		doc := SymbolDocument{catalog.options, rows, cursor}
		stamp := if catalog.deferred { d.files.stamp(view) } else { '' }
		return &FileSymbols[SymbolDocument]{uri, stamp, doc}
	}
	if cached := catalog.entries.get(uri) { return cached.data }
	input := read.input(uri, id) or {
		return &FileSymbols[SymbolTable[u8]]{ uri: uri }
	}
	size := input.text.content.len
	value := if size <= max_u8 {
		d.index_symbols[u8](input)!
	} else if size <= max_u16 {
		d.index_symbols[u16](input)!
	} else if u64(size) <= max_u32 {
		d.index_symbols[u32](input)!
	} else {
		d.index_symbols[int](input)!
	}
	d.files.poll(0)!
	if catalog.bytes + value.cost <= catalog.budget {
		catalog.entries.put(value)
		catalog.bytes += value.cost
	}
	return value.data
}

fn (read &WorkspaceRead) input(uri string, id FileId) !OutlineSource {
	file := read.files[uri] or { CapturedFile{} }
	documents := read.documents
	snapshot := documents.store.disk(id) or {
		content := file.disk or { documents.workspace_source.read(uri)! }
		text.Snapshot.new(content)!
	}
	return OutlineSource{uri, snapshot, file.syntax}
}

fn (mut s Session) document_symbols(request Call) !Payload {
	params := request.arguments[lsp.DocumentSymbolParams]()!
	view := s.documents.view(params.text_document.uri)!
	rows := s.documents.files.symbols(view)!.items
	cursor := view.text.cursor(s.documents.encoding)
	mut report := SymbolDocument{s.outline_options, rows, cursor}
	return report.encode(view.uri)
}

fn (mut s Session) workspace_symbols(request Call) !Payload {
	params := request.arguments[lsp.WorkspaceSymbolParams]()!
	if s.documents.symbols.options.is_empty() {
		return Payload.from([]SymbolInformation{})
	}
	read := s.documents.workspace()!
	pattern := Pattern.folded(params.query)
	mut query := WorkspaceSymbolSearch{
		Pattern: pattern
		Control: request.Control
	}
	for uri in read.graph.local {
		file := read.symbols(uri)!
		file.search(mut query)!
	}
	return query.items.finish()
}

fn (mut s Session) resolve_symbol(request Call) !Payload {
	symbol := request.arguments[WorkspaceSymbol[InputRange]]()!
	if range := symbol.location.range {
		range.range() or { return invalid_symbol }
		return request.params or { return invalid_symbol }
	}
	if !s.documents.symbols.deferred { return invalid_symbol }
	anchor := symbol.data or { return invalid_symbol }
	if anchor.slot < 0 { return invalid_symbol }
	uri := symbol.location.uri
	read := s.documents.workspace()!
	if !read.graph.local.includes(uri) { return stale_symbol }
	file := read.symbols(uri)!
	label := symbol.SymbolLabel
	range := file.resolve(label, anchor)!
	location := SymbolLocation[Range]{uri, range}
	resolved := WorkspaceSymbol[Range]{
		SymbolLabel: label
		location:    location
		data:        symbol.data
		tags:        symbol.tags
	}
	return Payload.from(resolved)
}

fn (mut s Session) prime_workspace(imports ?View) ! {
	mut d := &s.documents
	read := d.workspace()!
	mut cache := read.graph
	if d.symbols.budget == 0 || d.symbols.options.is_empty() {
		cache.warmed = cache.local.len
	}
	for cache.warmed < cache.local.len {
		d.files.poll(0)!
		uri := cache.local[cache.warmed]
		id := d.store.id(uri) or { FileId(-1) }
		if !d.store.is_open(id) { read.symbols(uri)! }
		cache.warmed++
	}
	if view := imports { d.export_request(view.uri)! }
}
