module analysis

import modules.hir { FileSource, Span }
import modules.resolve { DefinitionLink, SourceBindings }
import modules.vfs { FileId }

@[heap; noinit]
struct BoundSource {
	SourceBindings
	source Source
}

pub fn (mut p Project) definition(file FileId, offset int) ?DefinitionLink {
	source := p.query(file, offset) or { return none }
	return source.definition_at(offset)
}

fn (mut p Project) query[T](file FileId, selection T) !&BoundSource {
	region := $if T is int { Span{selection, selection} } $else { selection }
	if cached := p.bound {
		view := cached.source.view
		same_world := voidptr(cached.world) == voidptr(p.world)
		current := view.id == file && same_world
		covered := current && cached.scope().contains(region)
		if covered { return cached }
	}
	source := p.files[file] or { return error('missing source') }
	prepared, semantics := p.prepare(source, region)!
	mut retained := ?SourceBindings(none)
	if previous := p.bound {
		retained = previous.SourceBindings.revise(p.world, semantics)
	}
	bindings := retained or { p.world.bind_source(semantics)! }
	bound := &BoundSource{bindings, prepared}
	p.bound = bound
	return bound
}

fn (p &Project) prepare(source Source, region Span) !(Source, FileSource) {
	cached := p.bound or { return source.lower(region) }
	if cached.source.view.id != source.view.id {
		return source.lower(region)
	}
	mut prepared := source
	if voidptr(cached.source.view.text) == voidptr(source.view.text) {
		prepared = Source{ ...source, syntax: cached.source.syntax }
	}
	semantics := cached.reuse(prepared, region) or {
		return prepared.lower(region)
	}
	return prepared, semantics
}

fn (b &BoundSource) scope() Span {
	return b.semantics.region() or { Span{0, b.source.view.text.content.len} }
}

fn (mut p Project) release_closed() {
	cached := p.bound or { return }
	source := p.files[cached.source.view.id] or {
		p.bound = none
		return
	}
	if source.view.version == none && cached.source.view.version != none {
		p.bound = none
	}
}

fn (b &BoundSource) reuse(source Source, requested Span) ?FileSource {
	before := b.source.view.text.content
	after := source.view.text.content
	region := b.scope()
	if voidptr(b.source.view.text) == voidptr(source.view.text) {
		if !region.contains(requested) { return none }
		return b.semantics.relocated(source.index, 0)
	}
	whole := b.semantics.region() == none
	if whole && !b.source.index.same_declarations(source.index) {
		return none
	}
	if b.source.index.ids.len == 0 {
		return b.semantics.relocated(source.index, 0)
	}
	start_slot, _ := b.semantics.slots()
	owner := b.source.index.ids[start_slot]
	old := b.source.index.origin(owner)?
	current := source.index.origin(owner)?
	if !whole && !current.range.contains(requested) { return none }
	delta := current.range.start - old.range.start
	start := int_max(region.start, -delta)
	end := int_min(region.end, after.len - delta)
	if start > end { return none }
	for offset in start .. end {
		if before[offset] != after[offset + delta] { return none }
	}
	return b.semantics.relocated(source.index, delta)
}
