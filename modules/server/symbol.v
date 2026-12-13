module server

import strings
import modules.vfs { FileId, SourceFiles, UriFilter }
import modules.lexer { Pattern }
import modules.ast { ImportSummary }
import modules.project {
	CapturedFile,
	DiskFiles,
	Discovery,
}
import modules.analysis { OutlineScanner, OutlineSource, Symbol }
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
	uri     string
	data    IndexedSymbols
	cost    uint
	imports &ImportSummary = ast.no_imports
}

struct SymbolCatalog {
mut:
	options  lsp.SymbolOptions
	deferred bool
	budget   uint = 12 * 1024 * 1024
	entries  SourceFiles[CachedSymbols]
	bytes    uint
}

fn (mut c SymbolCatalog) remove(uri string) {
	memo := c.entries.take(uri) or { return }
	c.bytes -= memo.cost
}

fn (mut c SymbolCatalog) retain(sources UriFilter) {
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

struct SymbolIndexer {
	OutlineScanner
	read &WorkspaceRead
}

fn (mut d SymbolIndexer) index(file OutlineSource) !CachedSymbols {
	size := file.text.content.len
	if size <= max_u8 { return d.table[u8](file) }
	if size <= max_u16 { return d.table[u16](file) }
	if u64(size) <= max_u32 { return d.table[u32](file) }
	return d.table[int](file)
}

fn (mut d SymbolIndexer) table[T](input OutlineSource) !CachedSymbols {
	documents := d.read.documents
	settings := &documents.symbols
	cursor := input.text.cursor(documents.encoding)
	mut builder := SymbolBuilder[T]{
		options: settings.options
		cursor:  cursor
	}
	tree := d.scan(input, mut builder)!
	imports := if entry := d.read.graph.files[input.uri] {
		entry.imports
	} else {
		ImportSummary.read(tree.root())
	}
	mut stamp := ContentStamp('')
	if settings.deferred { stamp = ContentStamp.new(input.text.content) }
	table := SymbolTable[T]{builder.names.str(), builder.rows}
	file := &FileSymbols[SymbolTable[T]]{input.uri, stamp, table}
	storage := uint(builder.rows.cap) * sizeof(SymbolRow[T])
	paths := uint(imports.paths.cap) * sizeof(ast.BuildImport)
	header := sizeof(*imports) + uint(imports.module_name.len) + paths
	bytes := uint(table.names.len + stamp.len) + sizeof(*file)
	cost := bytes + storage + header
	return CachedSymbols{input.uri, file, cost, imports}
}

fn (mut d Documents) open_symbols(id FileId) !IndexedSymbols {
	view := d.project_view(id)!
	rows := d.files.symbols(view, .full)!.items
	cursor := view.text.cursor(d.encoding)
	doc := SymbolDocument{d.symbols.options, rows, cursor}
	stamp := if d.symbols.deferred { d.files.stamp(view) } else { '' }
	return &FileSymbols[SymbolDocument]{view.uri, stamp, doc}
}

fn (mut c SymbolCatalog) header(uri string) ?&ImportSummary {
	entry := c.entries[uri] or { return none }
	return entry.imports
}

fn (read &WorkspaceRead) prepare_symbols() ! {
	mut cache := read.graph
	if cache.warmed { return }
	mut d := read.documents
	provider := d.workspace_source
	if provider !is Discovery { return }
	source := provider as Discovery
	if source.fs !is project.Disk { return }
	mut catalog := &d.symbols
	if catalog.options.is_empty() { return }
	if catalog.bytes >= catalog.budget { return }
	mut files := DiskFiles{}
	for slot, uri in cache.local {
		d.files.poll(slot)!
		if uri in catalog.entries { continue }
		if d.store.find(uri, .loaded) == none { files << uri }
	}
	d.files.poll(0)!
	batches := files.collect[CachedSymbols, &WorkspaceRead](read)!
	for batch in batches {
		for entry in batch { catalog.include(entry) }
	}
	d.files.poll(0)!
	cache.warmed = true
}

fn (read &WorkspaceRead) read_batch(uris []string) ![]CachedSymbols {
	d := read.documents
	available := d.symbols.budget - d.symbols.bytes
	budget := available / uint(project.disk_workers)
	scanner := OutlineScanner{ Control: d.files.Control }
	mut reader := SymbolIndexer{scanner, read}
	mut files := []CachedSymbols{cap: uris.len / project.disk_workers + 1}
	mut bytes := uint(0)
	for slot := 0; slot < uris.len; slot += project.disk_workers {
		if reader.checkpoint(0) { break }
		uri := uris[slot]
		content := d.workspace_source.read(uri) or { continue }
		snapshot := text.Snapshot.new(content) or { continue }
		file := OutlineSource{ uri: uri, text: snapshot }
		entry := reader.index(file) or { break }
		bytes += entry.cost
		if bytes > budget { break }
		files << entry
	}
	return files
}

fn (mut c SymbolCatalog) include(entry CachedSymbols) {
	if c.bytes >= c.budget || entry.cost > c.budget - c.bytes { return }
	if entry.uri in c.entries { return }
	c.entries[entry.uri] = entry
	c.bytes += entry.cost
}

fn (read &WorkspaceRead) symbols(uri string) !IndexedSymbols {
	mut d := read.documents
	d.files.poll(0)!
	id := d.store.id(uri)
	if id != none && d.store.is_open(id) { return d.open_symbols(id)! }
	if cached := d.symbols.entries[uri] { return cached.data }
	input := read.input(uri, id) or { return stale_symbol }
	mut indexer := SymbolIndexer{d.files.OutlineScanner, read}
	file := indexer.index(input)!
	d.symbols.include(file)
	return file.data
}

fn (read &WorkspaceRead) input(uri string, id ?FileId) !OutlineSource {
	file := read.files[uri] or { CapturedFile{} }
	documents := read.documents
	snapshot := documents.store.disk(id) or {
		content := file.disk or { documents.workspace_source.read(uri)! }
		text.Snapshot.new(content)!
	}
	return documents.files.outline(uri, snapshot, file.syntax)
}

fn (mut s Session) workspace_symbols(request Call) !Payload {
	params := request.arguments[lsp.WorkspaceSymbolParams]()!
	mut d := &s.documents
	if d.symbols.options.is_empty() {
		return Payload.from([]SymbolInformation{})
	}
	read := d.workspace(.symbols)!
	read.prepare_symbols()!
	mut query := WorkspaceSymbolSearch{
		Pattern: Pattern.folded(params.query)
		Control: request.Control
	}
	for uri in read.graph.local { query.visit(read, uri)! }
	return query.items.finish()
}

fn (mut q WorkspaceSymbolSearch) visit(read &WorkspaceRead, uri string) ! {
	file := read.symbols(uri) or {
		if err !is Fault { return err }
		fault := err as Fault
		if fault == stale_symbol { return }
		return err
	}
	file.search(mut q)!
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
	read := s.documents.workspace(.symbols)!
	if !read.graph.local.includes(uri) { return stale_symbol }
	file := read.symbols(uri)!
	label := symbol.SymbolLabel
	range := file.resolve(label, anchor)!
	location := SymbolLocation[Range]{uri, range}
	item := WorkspaceSymbol[Range]{label, location, anchor, symbol.tags}
	return Payload.from(item)
}
