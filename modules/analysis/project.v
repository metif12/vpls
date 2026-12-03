module analysis

import modules.project { Module }
import modules.resolve { HierarchyType, World }
import modules.vfs { FileId }
import modules.hir {
	DefinitionLink,
	DefinitionTarget,
	ItemId,
	Occurrence,
	Span,
	SymbolId,
}
import modules.lexer { Identifier }
import modules.ast { Imports }

@[heap; noinit]
pub struct Project {
	weight uint
mut:
	world       &World
	occurrences ?ReferenceMemo
pub:
	revision u64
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
		p.world.control.check()!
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
	mut size := p.weight
	mut references := ?ReferenceMemo(none)
	if world.same_declarations(p.world) {
		references = p.reference_changes(sources)
	} else {
		size = p.revised_cost(sources)!
	}
	return &Project{
		...p
		world:       world
		revision:    revision
		occurrences: references
		weight:      size
	}
}

fn (p &Project) revised_cost(sources []Source) !uint {
	mut size := p.weight
	for source in sources {
		previous := p.world.input[Source](source.view.id) or {
			return error('unknown file')
		}
		size = size - previous.project_cost() + source.project_cost()
	}
	return size
}

pub fn Project.new(revision u64, modules []Module[Source], previous ?&Project) !&Project {
	mut size := uint(1)
	for input in modules {
		if input.files.any(it.view.revision != revision) {
			return error('mixed revisions')
		}
		for source in input.files { size += source.project_cost() }
	}
	prior_world := if prior := previous { ?&World(prior.world) } else { none }
	world := World.new(modules, prior_world)!
	return &Project{
		world:    world
		weight:   size
		revision: revision
	}
}

pub fn (mut p Project) hover(file FileId, offset int) ?Hover {
	link := p.definition(file, offset)?
	symbol := link.target.symbol
	target := p.source(symbol.owner.file)?
	if symbol.kind == .local {
		position := Span{offset, offset}
		bound := target.bind(position, p.world) or { return none }
		local := bound.semantics.local(symbol)?
		resolved := Resolved{hir.LocalMatch{local, link}, target.view.text}
		return resolved.hover()
	}
	presentation := target.index().presentation(symbol)?
	return Hover{Description{target.view.text, presentation}, link.source}
}

pub fn (p &Project) definition(file FileId, offset int) ?DefinitionLink {
	if p.world.control.checkpoint(0) { return none }
	input := p.source(file) or { return none }
	point := Span{offset, offset}
	owner := input.index().owner(point)?
	if link := input.index().declaration_at(owner, point) { return link }
	if reference := input.header(owner, point) {
		return p.world.type_reference(reference)
	}
	source := input.bind(point, p.world) or { return none }
	return source.definition_at(offset)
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
	p.world.control.check()!
	root := p.world.hierarchy_type(query.owner) or { return [] }
	return root.implementations(query.method)
}

pub struct Destination {
pub:
	source Source
	target DefinitionTarget
}

pub fn (p &Project) declaration(owner ItemId) ?Destination {
	source := p.source(owner.file)?
	target := source.index().declaration_target(owner)?
	return Destination{source, target}
}

pub struct TypeDeclaration {
	HierarchyType
	Destination
}

pub fn (p &Project) type_declaration(owner ItemId) ?TypeDeclaration {
	typ := p.world.hierarchy_type(owner)?
	return TypeDeclaration{typ, p.declaration(owner)?}
}

pub fn (p &Project) hierarchy_type(file FileId, offset int) ?TypeDeclaration {
	symbol := p.type_definition(file, offset)?.target.symbol
	if symbol.kind != .declaration { return none }
	return p.type_declaration(symbol.owner)
}

fn (p &Project) reference_changes(sources []Source) ?ReferenceMemo {
	memo := p.occurrences or { return none }
	mut pending := memo.pending.clone()
	for source in sources {
		id := source.view.id
		if id !in pending {
			pending << id
		}
	}
	return ReferenceMemo{ ...memo, pending: pending }
}

pub fn (mut p Project) references(file FileId, offset int) References {
	link := p.definition(file, offset) or { return References{} }
	symbol := link.target.symbol
	if symbol.kind == .declaration {
		return p.declaration_references(symbol)
	}
	source := p.source(file) or { return References{} }
	point := Span{offset, offset}
	bound := source.bind(point, p.world) or { return References{} }
	mut search := ReferenceSearch{ symbol: symbol }
	search.record(file, bound.names)
	if p.world.control.checkpoint(0) {
		return References{}
	}
	return References.new(mut search.entries)
}

pub fn (mut p Project) declaration_references(symbol SymbolId) References {
	if symbol.kind != .declaration {
		return References{}
	}
	memo := p.occurrences or { ReferenceMemo{ symbol: symbol } }
	reuse := p.occurrences != none && memo.symbol == symbol
	if reuse && memo.pending.len == 0 {
		return memo.found
	}
	owner := p.source(symbol.owner.file) or { return References{} }
	item := owner.index().item(symbol.owner) or { return References{} }
	ids := if reuse {
		memo.pending
	} else if item.module_local() {
		p.world.file_ids(symbol.owner.file)
	} else {
		p.world.file_ids()
	}
	entries := if reuse {
		memo.found.items.filter(it.file !in ids)
	} else {
		[]Occurrence{}
	}
	spelling := item.names[symbol.slot] or { return References{} }
	name := if word := Identifier.new(spelling) { word.name } else { '' }
	mut search := ReferenceSearch{
		symbol:  symbol
		name:    name
		entries: entries
	}
	if !reuse || symbol.owner.file in ids {
		target := owner.index().definition(symbol) or { return References{} }
		file := symbol.owner.file
		search.entries << Occurrence{file, target.selection, .declaration}
	}
	for step, id in ids {
		if p.world.control.checkpoint(step) {
			return References{}
		}
		source := p.source(id) or { continue }
		search.collect(mut p, source)
	}
	found := References.new(mut search.entries)
	if p.world.control.checkpoint(0) {
		return References{}
	}
	p.occurrences = ReferenceMemo{ symbol: symbol, found: found }
	return found
}
