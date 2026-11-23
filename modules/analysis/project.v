module analysis

import modules.project { Module }
import modules.resolve { World }
import modules.vfs { FileId }
import modules.hir { Span, SymbolId, DefinitionLink }
import modules.lexer { Identifier }
import modules.ast { Function }

@[heap; noinit]
pub struct Project {
	weight uint
mut:
	world       &World
	owner       FileId = FileId(-1)
	occurrences ?ReferenceMemo
pub:
	revision u64
}

pub fn (p &Project) source(file FileId) ?Source {
	source := p.world.input[Source](file)?
	view := source.view.at_revision(p.revision)
	return Source{ ...source, view: view }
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
	owner := if prior := previous { prior.owner } else { FileId(-1) }
	return &Project{
		owner:    owner
		world:    world
		weight:   size
		revision: revision
	}
}

pub fn (mut p Project) highlights[T](file FileId, range Span, mut output T) ! {
	input := p.source(file) or { return error('missing source') }
	snapshot := input.view.text
	if range.start < 0 || range.end > snapshot.content.len {
		return error('highlight range outside source')
	}
	if range.start > range.end {
		return error('reversed highlight range')
	}
	if range.start == range.end {
		return
	}
	root := input.region(range, p.world.control)!
	source := input.bind(root, p.world)!
	mut walk := root.walk()
	walk.skip_before(range.start)
	mut query := HighlightQuery{ project: p, source: source }
	control := p.world.control
	for step := 0; ; step++ {
		if control.checkpoint(step) {
			return error('request cancelled')
		}
		token := walk.seek(.token) or { break }
		if token.start >= range.end { break }
		if token.end <= range.start { continue }
		highlight := query.highlight(token)
		if highlight.kind != .none { output.write(highlight)! }
	}
}

pub fn (mut p Project) hover(file FileId, offset int) ?Hover {
	link := p.definition(file, offset)?
	symbol := link.target.symbol
	target := p.source(symbol.owner.file)?
	if symbol.kind == .local {
		return target.local(offset, p.world.control)?.hover()
	}
	presentation := target.index().presentation(symbol)?
	return Hover{Description{target.view.text, presentation}, link.source}
}

pub fn (mut p Project) definition(file FileId, offset int) ?DefinitionLink {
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

pub fn (mut p Project) type_definition(file FileId,
	offset int) ?DefinitionLink {
	link := p.definition(file, offset)?
	target := if link.target.symbol.kind == .local {
		source := p.source(file)?
		bound := source.bind(Span{offset, offset}, p.world) or { return none }
		bound.local_type(link.target)?
	} else {
		p.world.declared_type_target(link.target)?
	}
	return DefinitionLink{link.source, target}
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
		[]Reference{}
	}
	spelling := item.names[symbol.slot] or { return References{} }
	name := if word := Identifier.new(spelling) { word.name } else { '' }
	mut search := ReferenceSearch{
		symbol:  symbol
		name:    name
		entries: entries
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

@[noinit]
pub struct Signature {
	Description
pub:
	parameters []Span
	active     int
}

pub fn (mut p Project) signature(site CallSite) ?Signature {
	input := p.source(site.view.id)?
	if voidptr(input.view.text) != voidptr(site.view.text) {
		return none
	}
	link := p.definition(site.view.id, site.offset)?
	symbol := link.target.symbol
	source := p.source(symbol.owner.file) or { return none }
	if symbol.kind != .declaration { return none }
	item := source.index().item(symbol.owner)?
	if item.kind !in [.function_declaration, .interface_method] {
		return none
	}
	origin := source.index().origin(symbol.owner)?
	declaration := origin.range.exact(source.queries.syntax.tree, item.kind)?
	function := Function.cast(declaration)?
	presentation := source.index().presentation(symbol)?
	description := Description{source.view.text, presentation}
	base := origin.signature.start
	mut parameters := []Span{}
	for parameter in function.parameters() {
		mut names := ast.Children.new[ast.Name](parameter.syntax)
		start := parameters.len
		for name in names {
			parameters << Span{name.start - base, name.end - base}
		}
		if parameters.len - start > 1 {
			continue
		}
		parameters.trim(start)
		node := parameter.syntax
		end := node.trimmed_end()
		parameters << Span{node.start - base, end - base}
	}
	active := int_min(site.argument, parameters.len - 1)
	return Signature{description, parameters, active}
}
