module server

import strings
import modules.vfs { FileId, View }
import modules.lexer { Pattern }
import modules.project { CapturedFile, CapturedSources }
import modules.analysis { Symbol }
import modules.lsp { Location, SymbolDocument, SymbolInformation }
import modules.rpc { ArrayOutput, Payload }
import modules.text { Position, Range }

interface SearchableSymbols {
	search(query &Pattern, mut items ArrayOutput) !
}

struct CachedSymbols {
	data SearchableSymbols
	cost uint
}

struct SymbolOptions {
mut:
	document  lsp.SymbolOptions
	workspace lsp.SymbolOptions
}

struct SymbolCatalog {
mut:
	entries map[string]CachedSymbols
	bytes   uint
	budget  uint = 8 * 1024 * 1024
}

fn (mut c SymbolCatalog) remove(uri string) {
	memo := c.entries[uri] or { return }
	c.bytes -= memo.cost
	c.entries.delete(uri)
}

fn (mut c SymbolCatalog) retain[T](sources T) {
	for uri in c.entries.keys() {
		if !sources.includes(uri) { c.remove(uri) }
	}
}

struct SymbolRow[T] {
mut:
	name_end T
	parent   T
	kind     T
	line     T
	column   T
	end_line T
	end_col  T
}

fn (row SymbolRow[int]) pack[T]() SymbolRow[T] {
	mut packed := SymbolRow[T]{}
	$for field in SymbolRow[int].fields {
		packed.$(field.name) = T(row.$(field.name))
	}
	return packed
}

struct SymbolTable[T] {
	uri   string
	names string
	rows  []SymbolRow[T]
}

fn (t SymbolTable[T]) name(slot int) string {
	start := if slot == 0 { 0 } else { int(t.rows[slot - 1].name_end) }
	return t.names.substr_unsafe(start, int(t.rows[slot].name_end))
}

fn (t &SymbolTable[T]) cache_cost() uint {
	rows := uint(t.rows.cap) * sizeof(SymbolRow[T])
	return sizeof(SymbolTable[T]) + uint(t.names.len) + rows
}

fn (t &SymbolTable[T]) search(query &Pattern, mut items ArrayOutput) ! {
	for slot, row in t.rows {
		name := t.name(slot)
		if !query.contains(name) { continue }
		parent := int(row.parent) - 1
		owner := if parent >= 0 { t.name(parent) } else { none }
		start := Position{int(row.line), int(row.column)}
		end := Position{int(row.end_line), int(row.end_col)}
		location := Location{t.uri, Range{start, end}}
		items.write(SymbolInformation{name, int(row.kind), location, owner})
	}
}

struct SymbolIndex {
	documents &Documents
	options   lsp.SymbolOptions
	captured  CapturedSources
mut:
	lines   text.LineIndex
	rows    []SymbolRow[int]
	names   strings.Builder
	maximum int
}

fn (mut s SymbolIndex) write(row Symbol) ! {
	range := s.lines.range(row.start, row.end, s.documents.encoding)!
	s.names.write_string(row.name)
	s.rows << SymbolRow[int]{
		name_end: s.names.len
		parent:   row.parent + 1
		kind:     s.options.kind(row.kind)
		line:     range.start.line
		column:   range.start.character
		end_line: range.end.line
		end_col:  range.end.character
	}
	column := int_max(range.start.character, range.end.character)
	s.maximum = int_max(s.maximum, int_max(column, range.end.line))
}

fn (s &SymbolIndex) pack[T](uri string, names string) CachedSymbols {
	rows := s.rows.map(it.pack[T]())
	table := &SymbolTable[T]{uri, names, rows}
	return CachedSymbols{table, table.cache_cost()}
}

fn (mut s SymbolIndex) file(uri string) !SearchableSymbols {
	mut d := s.documents
	d.files.poll(0)!
	id := d.store.id(uri) or { FileId(-1) }
	if d.store.is_open(id) {
		view := d.project_view(id)!
		outline := d.files.symbols(view)!
		return SymbolDocument{s.options, d.encoding, view, outline.items}
	}
	mut catalog := &d.symbols
	if cached := catalog.entries[uri] { return cached.data }
	file := s.captured[uri] or { CapturedFile{} }
	source := d.disk_source(uri, id, file.disk) or { return &SymbolTable[u8]{} }
	s.lines.reset(source)
	s.rows.clear()
	s.names.clear()
	s.maximum = 0
	d.files.disk_outline(uri, source, file.syntax, mut s)!
	names := s.names.str()
	size := int_max(s.maximum, int_max(s.rows.len, names.len))
	value := if size <= max_u8 {
		s.pack[u8](uri, names)
	} else if size <= max_u16 {
		s.pack[u16](uri, names)
	} else if u64(size) <= max_u32 {
		s.pack[u32](uri, names)
	} else {
		s.pack[int](uri, names)
	}
	d.files.poll(0)!
	if catalog.bytes + value.cost <= catalog.budget {
		catalog.entries[uri] = value
		catalog.bytes += value.cost
	}
	return value.data
}

fn (d &Documents) disk_source(uri string, id FileId, captured ?string) !text.Source {
	if disk := d.store.disk(id) { return disk.Source }
	content := captured or { d.workspace_source.read(uri)! }
	return text.Source.new(content)
}

fn (mut s Session) document_symbols(request Call) !Payload {
	params := request.arguments[lsp.DocumentSymbolParams]()!
	view := s.documents.view(params.text_document.uri)!
	rows := s.documents.files.symbols(view)!.items
	encoding := s.documents.encoding
	report := SymbolDocument{s.symbols.document, encoding, view, rows}
	return report.encode()
}

fn (mut s Session) workspace_symbols(request Call) !Payload {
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

fn (mut s Session) prime_workspace(imports ?View) ! {
	mut d := &s.documents
	read := d.workspace()!
	mut cache := read.graph
	if d.symbols.budget == 0 || s.symbols.workspace.is_empty() {
		cache.warmed = cache.local.len
	}
	mut index := SymbolIndex{
		documents: d
		options:   s.symbols.workspace
		captured:  read.files
	}
	for cache.warmed < cache.local.len {
		d.files.poll(0)!
		uri := cache.local[cache.warmed]
		id := d.store.id(uri) or { FileId(-1) }
		if id !in d.lost && uri !in d.symbols.entries { index.file(uri)! }
		cache.warmed++
	}
	if view := imports { d.export_request(view.uri)! }
}
