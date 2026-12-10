module analysis

import modules.task { Cancellation, Control }
import modules.storage { Cache, CacheEntry }
import modules.hir { Registry, Span }
import modules.vfs { FileId, Store, View }
import modules.parser { EntryPoint, Parse, ParseBuffer }
import modules.ast { ImportSummary }
import modules.syntax { Tree }
import modules.project {
	SourceCache,
	SourceInputs,
	CapturedSources,
}
import modules.text

struct FileMemo {
mut:
	registry    Registry
	stamp       text.ContentStamp
	view        View
	header_tree ?&Tree
	parsed      ?&Parse
	queries     ?&Regions
	imports     ?&ImportSummary
	outline     ?Outline
	colors      ?ColorIndex
	repairs     [2]&DelimiterPlan = [no_delimiters, no_delimiters]!
}

fn (m &FileMemo) cache_cost() uint {
	mut bytes := uint(m.view.text.content.len) + 1
	if index := m.colors {
		bytes += uint(index.items.cap) * sizeof(ColorLiteral)
		bytes += uint(index.constructors) * sizeof(ColorConstructor)
	}
	if header := m.header_tree { bytes += header.packed_bytes() }
	for plan in m.repairs {
		bytes += uint(plan.edits.cap) * sizeof(text.Replacement)
	}
	outline := m.outline or { return bytes }
	rows := uint(outline.items.cap) * sizeof(Symbol)
	return bytes + rows + uint(outline.entries.cap) * sizeof(int)
}

fn (m &FileMemo) symbols(query OutlineQuery) ?Outline {
	outline := m.outline?
	if outline.query.entries_only && !query.entries_only { return none }
	return outline
}

fn (mut m FileMemo) publish(file &Parse) {
	if mut owner := m.queries {
		owner.input(file)
	}
	m.header_tree = none
	m.parsed = file
}

fn (m &FileMemo) previous(entry EntryPoint) ?&Parse {
	if entry == .file {
		complete := if owner := m.queries { owner.parsed() } else { none }
		if file := complete { return file }
	}
	parsed := m.parsed?
	full := entry == .declarations && parsed.entry == .file
	return if full || parsed.entry == entry { parsed } else { none }
}

@[heap; noinit]
pub struct Files {
	Control
	store &Store
mut:
	recency &Cache[FileMemo]   = &Cache[FileMemo]{}
	bodies  &Cache[RegionMemo] = &Cache[RegionMemo]{}
	files   map[FileId]&CacheEntry[FileMemo]
	pinned  map[FileId]bool
	parsing &ParseBuffer = &ParseBuffer{ limit: 1024 * 1024 }
}

pub fn Files.new(store &Store) &Files {
	return &Files{ store: store }
}

fn (mut d Files) input(view View) &CacheEntry[FileMemo] {
	pinned := view.id in d.pinned || d.store.is_open(view.id)
	mut memo := d.files[view.id] or {
		registry := Registry{ file: view.id }
		input := FileMemo{ registry: registry, view: view }
		created := d.recency.insert(input, pinned: pinned)
		d.files[view.id] = created
		created
	}
	memo.pin(pinned)
	memo.touch()
	if voidptr(memo.value.view.text) == voidptr(view.text) { return memo }
	if mut queries := memo.value.queries { queries.detach() }
	memo.value = FileMemo{
		view:     view
		registry: memo.value.registry
		parsed:   memo.value.parsed
	}
	memo.changed()
	return memo
}

pub fn (mut d Files) seed(sources CapturedSources) {
	for uri, file in sources {
		parsed := file.syntax or { continue }
		if d.matching_file(uri, parsed.tree.source) != none { continue }
		id := d.store.id(uri) or { continue }
		view := d.store.view(id) or { continue }
		if view.text.content != parsed.tree.source { continue }
		mut memo := d.input(view)
		memo.value.publish(parsed)
		memo.value.imports = file.imports
	}
}

pub fn (mut d Files) parse(view View, entry EntryPoint) !File {
	mut memo := d.input(view)
	return d.parse_cached(mut memo, entry)
}

@[noinit]
pub struct Inspection {
	parsed ?&Parse
	text   &text.Snapshot
pub:
	changed_at u64
}

pub fn (mut d Files) inspect(view View) !Inspection {
	mut memo := d.input(view)
	parsed := if view.version != none || memo.value.previous(.file) != none {
		?&Parse(d.parse_cached(mut memo, .file)!.syntax)
	} else {
		none
	}
	return Inspection{parsed, view.text, memo.value.view.revision}
}

pub fn (i Inspection) file(mut files Files) !File {
	parsed := i.parsed or {
		files.parsing.source(i.text.content, .file, files.Control)!
	}
	return File{i.text, parsed}
}

fn (mut d Files) parse_cached(mut memo CacheEntry[FileMemo],
	entry EntryPoint) !File {
	d.poll(0)!
	view := memo.value.view
	parsed := if previous := memo.value.previous(entry) {
		if previous.tree.source == view.text.content {
			return File{view.text, previous}
		}
		d.parsing.revise(previous, view.text.content, d.Control)!
	} else {
		d.parsing.source(view.text.content, entry, d.Control)!
	}
	d.poll(0)!
	memo.value.publish(parsed)
	return File{view.text, parsed}
}

pub fn (mut d Files) delimiter_fix(view View, range Span) !text.Replacements {
	mut memo := d.input(view)
	parsed := d.parse_cached(mut memo, .file)!.syntax
	slots := DiagnosticSlots.within(parsed.diagnostics, range)
	if slots.first == slots.end { return no_delimiters.edits }
	whole := DiagnosticSlots{0, parsed.diagnostics.len}
	key := int(slots == whole)
	cached := memo.value.repairs[key]
	if cached.slots == slots { return cached.edits }
	plan := slots.verify(parsed, mut d.parsing, d.Control)!
	d.poll(0)!
	memo.value.repairs[key] = plan
	memo.changed()
	return plan.edits
}

pub fn (mut d Files) source(view View) !Source {
	mut memo := d.input(view)
	d.poll(0)!
	if owner := memo.value.queries { return Source{owner, view} }
	file := d.parse_cached(mut memo, .declarations)!
	mut registry := memo.value.registry
	revision := registry.capture(file.syntax.tree)
	d.poll(0)!
	mut queries := &Regions{
		syntax:   file.syntax
		parsing:  d.parsing
		cache:    d.bodies
		revision: revision
	}
	queries.input(file.syntax)
	memo.value.registry = registry
	memo.value.queries = queries
	return Source{queries, view}
}

pub fn (mut d Files) imports(view View) !&ImportSummary {
	mut memo := d.input(view)
	if known := memo.value.imports { return known }
	tree := d.import_tree(view)!
	summary := ImportSummary.read(tree.root())
	memo.value.imports = summary
	return summary
}

pub fn (mut d Files) import_tree(view View) !&Tree {
	mut memo := d.input(view)
	content := view.text.content
	if header := memo.value.header_tree { return header }
	if file := memo.value.parsed {
		if file.tree.source == content { return file.tree }
	}
	parsed := d.parsing.imports(content, d.Control)!
	if memo.value.parsed == none && parsed.tree.source.len == content.len {
		memo.value.publish(parsed)
	} else {
		memo.value.header_tree = parsed.tree
	}
	memo.changed()
	return parsed.tree
}

pub fn (mut d Files) stamp(view View) text.ContentStamp {
	mut memo := d.input(view)
	if memo.value.stamp == '' {
		memo.value.stamp = text.ContentStamp.new(view.text.content)
	}
	return memo.value.stamp
}

pub fn (mut d Files) symbols(view View, query OutlineQuery) !Outline {
	d.poll(0)!
	entry := d.files[view.id] or { d.input(view) }
	prior := entry.value.outline or { Outline{} }
	reuse := prior.query == query && prior.items.len > 0
	previous := if reuse { entry.value.parsed } else { none }
	mut memo := d.input(view)
	if ready := memo.value.symbols(query) { return ready }
	file := d.parse_cached(mut memo, .declarations)!
	tree := file.syntax.tree
	outline := if old := previous {
		prior.revise(old.tree, tree, d.Control)!
	} else {
		query.collect(tree.root().children(), [], d.Control)!
	}
	memo.value.outline = outline
	memo.changed()
	return outline
}

fn (mut d Files) imports_unchanged(previous Source, view View) !bool {
	if voidptr(view.text) == voidptr(previous.view.text) { return true }
	current := d.imports(view)!
	observed := ImportSummary.read(previous.queries.syntax.tree.root())
	return current.paths == observed.paths
}

pub fn (d &Files) inputs() SourceInputs {
	return SourceInputs{
		control:  d.Control
		store:    d.store
		overlays: d.store.overlays()
		cache:    SourceCache(d)
		parsing:  d.parsing
	}
}

fn (d &Files) matching_file(uri string, content string) ?&CacheEntry[FileMemo] {
	id := d.store.id(uri)?
	memo := d.files[id] or { return none }
	file := memo.value.parsed?
	return if file.tree.source == content { memo } else { none }
}

pub fn (d &Files) cached_imports(uri string, content string) ?&ImportSummary {
	memo := d.files[d.store.id(uri)?] or { return none }
	value := &memo.value
	if value.view.text.content == content {
		if summary := value.imports { return summary }
	}
	file := value.parsed?
	if file.tree.source != content { return none }
	return ImportSummary.read(file.tree.root())
}

pub fn (mut d Files) release(id FileId) {
	mut memo := d.files[id] or { return }
	memo.remove()
	if mut owner := memo.value.queries {
		owner.detach()
	}
	d.files.delete(id)
	if d.files.len == 0 {
		d.parsing.clear()
	}
}

fn (mut d Files) retain(ids map[FileId]bool) {
	for id in d.files.keys() {
		if id !in ids { d.release(id) }
	}
	d.pin(ids)
}

pub fn (d &Files) cached(id FileId) ?&Parse {
	memo := d.files[id] or { return none }
	return memo.value.parsed
}

pub fn (d &Files) len() int {
	return d.files.len
}

pub fn (mut d Files) budget(bytes uint) {
	d.parsing.budget(bytes)
}

fn (mut d Files) pin(ids map[FileId]bool) {
	for id, _ in d.pinned {
		if id in ids { continue }
		mut entry := d.files[id] or { continue }
		open := d.store.is_open(id)
		if !open && d.store.disk(id) == none {
			d.release(id)
			continue
		}
		entry.pin(open)
	}
	for id, _ in ids {
		if mut entry := d.files[id] { entry.pin(true) }
	}
	d.pinned = ids
}

pub fn (mut d Files) trim() []string {
	limit := d.parsing.limit
	for {
		mut entry := d.bodies.excess(limit) or { break }
		if reduced := entry.value.retained(limit) {
			entry.value = reduced
			entry.changed()
			continue
		}
		mut owner := entry.value.owner
		owner.remove(entry.value.id)
	}
	mut removed := []string{}
	for {
		entry := d.recency.excess(limit) or { break }
		removed << entry.value.view.uri
		d.release(entry.value.view.id)
	}
	return removed
}

pub fn (mut d Files) cancel_with(token ?&Cancellation) {
	d.Control = Control{ token: token }
}

fn (mut d Files) clear() {
	d.parsing.clear()
	for id in d.files.keys() { d.release(id) }
	d = Files{ store: d.store, Control: d.Control, parsing: d.parsing }
}

pub struct OutlineSource {
pub:
	uri    string
	text   &text.Snapshot @[required]
	syntax ?&Parse
}

pub fn (mut d Files) disk_outline[T](input OutlineSource, mut output T) ! {
	content := input.text.content
	memo := d.matching_file(input.uri, content)
	parsed := if entry := memo {
		d.poll(0)!
		if ready := entry.value.symbols(OutlineQuery{}) {
			ready.write(mut output)!
			return d.poll(0)
		}
		entry.value.parsed or { return error('missing cached syntax') }
	} else if fresh := input.syntax {
		if fresh.tree.source != content {
			return error('outline source changed')
		}
		fresh
	} else {
		d.parsing.source(content, .declarations, d.Control)!
	}
	root := (parsed.tree).root()
	OutlineQuery{}.visit(root.children(), 0, d.Control, mut output)!
}
