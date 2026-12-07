module analysis

import modules.project { Module }
import modules.resolve { HierarchyType, MemberSite, World }
import modules.vfs { FileId }
import modules.hir {
	DefinitionLink,
	DefinitionTarget,
	ItemId,
	NameSite,
	SymbolId,
	Occurrence,
	Occurrences,
	Span,
}
import modules.ast { Imports }

@[heap; noinit]
pub struct Project {
mut:
	world       &World
	occurrences ?ReferenceMemo
	instances   InstanceCache
pub:
	revision        u64
	declarations_at u64
}

fn Project.indexed(world &World, revision u64) &Project {
	return &Project{
		world:           world
		revision:        revision
		declarations_at: revision
	}
}

pub fn (p &Project) source(file FileId) ?Source {
	source := p.world.input[Source](file)?
	view := source.view.at_revision(p.revision)
	return Source{ ...source, view: view }
}

pub struct ImportLink {
pub:
	range  Span
	target string
}

pub fn (p &Project) import_links(file FileId) ![]ImportLink {
	source := p.source(file) or { return error('missing source') }
	root := source.queries.syntax.tree.root()
	mut links := []ImportLink{}
	for path in Imports.from(root) {
		p.world.control.poll(0)!
		id := p.world.import_file(file, path.name) or { continue }
		target := p.source(id) or { continue }
		range := Span{path.start, path.end}
		links << ImportLink{range, target.view.uri}
	}
	return links
}

fn (p &Project) source_bytes() uint {
	mut bytes := uint(0)
	for id in p.world.file_ids() {
		source := p.world.input[Source](id) or { continue }
		bytes += uint(source.view.text.content.len)
	}
	return bytes
}

pub fn (p &Project) refresh(revision u64, sources []Source) !&Project {
	if revision < p.revision {
		return error('stale project revision')
	}
	if sources.any(it.view.revision != revision) {
		return error('mixed revisions')
	}
	world := p.world.refresh(sources)!
	if !world.same_declarations(p.world) {
		return Project.indexed(world, revision)
	}
	return &Project{
		...p
		world:       world
		revision:    revision
		occurrences: p.reference_changes(sources)
		instances:   InstanceCache{}
	}
}

pub fn Project.new(revision u64, modules []Module[Source], previous ?&Project) !&Project {
	for input in modules {
		if input.files.any(it.view.revision != revision) {
			return error('mixed revisions')
		}
	}
	prior_world := if prior := previous { ?&World(prior.world) } else { none }
	world := World.new(modules, prior_world)!
	return Project.indexed(world, revision)
}

pub type DefinitionSite = hir.DefinitionLink | resolve.MemberSite

pub fn (p &Project) definition_site(file FileId, offset int) ?DefinitionSite {
	if p.world.control.checkpoint(0) { return none }
	input := p.source(file)?
	point := Span{offset, offset}
	index := input.index()
	owner := index.owner(point)?.item
	if link := index.declaration_at(owner, point) { return link }
	if reference := input.header(owner, point) {
		link := p.world.header_definition(reference)?
		return link
	}
	source := input.bind(point, p.world) or { return none }
	if link := source.definition_at(offset) { return link }
	site := NameSite.at(source.dependent, offset)?
	return site
}

pub fn (p &Project) definition(file FileId, offset int) ?DefinitionLink {
	site := p.definition_site(file, offset)?
	if site is DefinitionLink { return site }
	member := site as MemberSite
	targets := p.members(member).symbols
	if targets.len != 1 { return none }
	target := p.world.definition(targets[0])?
	return DefinitionLink{member.selection, target}
}

pub fn (p &Project) type_definition(file FileId,
	offset int) ?DefinitionLink {
	link := p.definition(file, offset)?
	destination := p.world.type_destination(link.target)?
	if destination is hir.DefinitionTarget {
		return DefinitionLink{link.source, destination}
	}
	source := p.source(file)?
	bound := source.bind(Span{offset, offset}, p.world) or { return none }
	origin := destination as resolve.BodyType
	target := origin.at(&bound, link)?
	return DefinitionLink{link.source, target}
}

@[noinit]
pub struct ImplementationQuery {
	owner  ItemId
	method ?ItemId
pub:
	source Span
}

pub fn (p &Project) implementation_at(file FileId, offset int) ?ImplementationQuery {
	link := p.definition(file, offset)?
	symbol := link.target.symbol
	if symbol.kind != .declaration { return none }
	index := p.source(symbol.owner.file)?.index()
	item := index.item(symbol.owner)?
	if item.kind == .interface_declaration {
		return ImplementationQuery{symbol.owner, none, link.source}
	}
	if item.kind != .interface_method || item.parent < 0 { return none }
	return ImplementationQuery{index.id(item.parent), symbol.owner, link.source}
}

pub fn (p &Project) implementations(query ImplementationQuery) ![]ItemId {
	p.world.control.poll(0)!
	root := p.world.hierarchy_type(query.owner) or { return [] }
	return root.implementations(query.method)
}

pub struct TypeDeclaration {
	HierarchyType
	Declaration
}

pub fn (p &Project) type_declaration(owner ItemId) ?TypeDeclaration {
	typ := p.world.hierarchy_type(owner)?
	return TypeDeclaration{typ, p.declared(owner.symbol())?}
}

pub fn (p &Project) hierarchy_type(file FileId, offset int) ?TypeDeclaration {
	symbol := p.type_definition(file, offset)?.target.symbol
	if symbol.kind != .declaration { return none }
	return p.type_declaration(symbol.owner)
}

fn (p &Project) reference_changes(sources []Source) ?ReferenceMemo {
	memo := p.occurrences or { return none }
	if sources.len == 0 { return memo }
	if memo.found.dispatch.has(.dependent) { return none }
	mut pending := memo.pending.clone()
	for source in sources { pending[source.view.id] = true }
	return ReferenceMemo{ ...memo, pending: pending }
}

pub fn (mut p Project) references(file FileId, offset int) Occurrences {
	site := p.definition_site(file, offset) or { return hir.no_occurrences }
	return p.references_at(file, site, none)
}

pub fn (mut p Project) references_at(file FileId,
	site DefinitionSite, only ?FileId) Occurrences {
	if site is MemberSite {
		mut uses := []Occurrence{}
		for id in p.members(site).symbols {
			uses << p.declaration_references(id, only).items
		}
		return Occurrences.sorted(mut uses)
	}
	link := site as DefinitionLink
	symbol := link.target.symbol
	if symbol.kind == .declaration {
		return p.declaration_references(symbol, only).Occurrences
	}
	source := p.source(file) or { return hir.no_occurrences }
	bound := source.bind(link.source, p.world) or {
		return hir.no_occurrences
	}
	mut hits := []Occurrence{}
	bound.occurrences(symbol, mut hits)
	if p.world.control.checkpoint(0) {
		return hir.no_occurrences
	}
	return Occurrences.sorted(mut hits).in_file(only)
}

pub fn (mut p Project) declaration_references(symbol SymbolId,
	only ?FileId) References {
	memo := p.occurrences or { ReferenceMemo{ symbol: symbol } }
	reuse := p.occurrences != none && memo.symbol == symbol
	pending := memo.pending
	fresh := if id := only { id !in pending } else { pending.len == 0 }
	if reuse && fresh {
		return References{memo.found.in_file(only), memo.found.dispatch}
	}
	decl := p.declared(symbol) or { return References{} }
	mut changed := ?[]FileId(none)
	mut entries := []Occurrence{}
	if file := only {
		changed = [file]
	} else if reuse {
		changed = memo.pending.keys()
		entries = memo.found.items.filter(it.file !in memo.pending)
	}
	mut search := ReferenceSearch{ entries: entries }
	file := symbol.owner.file
	include := if files := changed { file in files } else { true }
	if include {
		search.entries << Occurrence{file, decl.selection, .declaration}
	}
	decl.regions(p).visit(mut search, changed)
	if p.world.control.checkpoint(0) { return References{} }
	uses := Occurrences.sorted(mut search.entries)
	found := References{uses, search.dispatch}
	if only == none { p.occurrences = ReferenceMemo{symbol, found, {}} }
	return found
}
