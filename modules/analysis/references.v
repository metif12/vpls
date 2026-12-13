module analysis

import modules.hir { BodyId, Occurrence, Occurrences, SymbolId }
import modules.vfs { FileId }
import modules.lexer { Identifier }
import modules.resolve { BindingBuffer, BindingFacts, World }

struct ReferenceMemo {
	symbol  SymbolId
	found   References
	pending map[FileId]bool
}

@[flag]
enum MemberDispatch {
	external
	dependent
	shared
}

struct ReferenceSearch {
mut:
	bindings BindingBuffer = BindingBuffer{ detail: .names }
	entries  []Occurrence
	dispatch MemberDispatch
}

struct NamedRegions {
	project &Project
	decl    Declaration
	name    string
}

fn (d Declaration) regions(project &Project) NamedRegions {
	name := d.name()
	key := if name.is_identifier() { name } else { '' }
	return NamedRegions{project, d, key}
}

enum ScanMode {
	all
	templates
}

fn (q NamedRegions) visit[T](mut visitor T, changed ?[]FileId) {
	world := q.project.world
	direct := changed or { q.decl.reference_files(world) }
	for id in direct { q.scan(id, .all, mut visitor) }
	if changed != none || !q.decl.is_member() { return }
	if !q.decl.item.modifiers.has(.exported) { return }
	files := world.file_ids(none)
	if files.len == direct.len { return }
	mut visible := map[FileId]bool{}
	for id in direct { visible[id] = true }
	for id in files {
		if id !in visible { q.scan(id, .templates, mut visitor) }
	}
}

fn (q NamedRegions) scan[T](file FileId, mode ScanMode, mut visitor T) {
	control := q.project.world.control
	if control.checkpoint(0) { return }
	source := q.project.source(file) or { return }
	content := source.view.text.content
	Identifier.find(content, q.name, 0) or { return }
	surface := source.index().surface
	slots := surface.templates
	templates := mode == .templates
	if templates && slots.len == 0 { return }
	mut walk := source.queries.tree(0).walk()
	count := if templates { slots.len } else { surface.items.len }
	mut end := 0
	for i in 0 .. count {
		if control.checkpoint(i) { return }
		slot := if templates { slots[i] } else { i }
		origin := surface.region_origin(slot) or { continue }
		if origin.range.start < end { continue }
		end = origin.range.end
		if !origin.mentions(content, q.name) { continue }
		id := BodyId(slot + 1)
		ready := source.prepare_body(id, mut walk, control) or { continue }
		visitor.region(q, ready)
		if ready.region.id == 0 { return }
	}
}

fn (mut r ReferenceSearch) candidates(query NamedRegions,
	area PreparedRegion) !BindingFacts {
	world := query.project.world
	if cached := area.entry.value.bound {
		if cached.in_world(world) != none { return cached }
	}
	return r.bindings.candidates(world, area.region, query.name)
}

fn (mut r ReferenceSearch) region(query NamedRegions, area PreparedRegion) {
	p := query.project
	facts := r.candidates(query, area) or { return }
	file := facts.semantics.index.file
	symbol := query.decl.symbol
	facts.occurrences(symbol, mut r.entries)
	if !query.decl.is_member() { return }
	for site in facts.dependent {
		use := site.body.reference(site.id)
		if query.name != '' && query.name != use.identifier() { continue }
		r.dispatch.set(.dependent)
		binding := p.members(site)
		if binding.external { r.dispatch.set(.external) }
		if !binding.symbols.any(it == symbol) { continue }
		if binding.symbols.len > 1 { r.dispatch.set(.shared) }
		kind := use.occurrence(site.body)
		r.entries << Occurrence{file, site.selection, kind}
	}
}

fn (d Declaration) reference_files(world &World) []FileId {
	file := d.symbol.owner.file
	if d.item.module_local() { return world.file_ids(file) }
	return world.consumers(file)
}

fn (d Declaration) is_member() bool {
	return d.item.modifiers.has(.method) || d.item.parent >= 0
}

pub fn (d Declaration) local_search(project &Project) bool {
	if !d.item.module_local() { return false }
	if d.item.is_template() {
		binding := project.bindings(d.symbol.owner) or { return false }
		return !binding.external
	}
	if !d.is_member() { return true }
	found := project.declaration_references(d.symbol)
	return !found.dispatch.has(.external)
}

@[noinit]
pub struct References {
	Occurrences
	dispatch MemberDispatch
}
