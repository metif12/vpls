module hir

import modules.task { Control }
import modules.ast { Function }
import modules.syntax { Element, Tree, Walk }

@[noinit]
pub struct HeaderFragment {
pub:
	owner      ItemId     @[required]
	references HeaderRefs @[required]
}

@[heap; noinit]
pub struct Region {
	input ?&BodyOrigin
pub:
	id        BodyId
	index     &Index @[required]
	fragments []HeaderFragment
	bodies    []&Body
}

pub fn (s &Region) slots() (int, int) {
	if s.id == 0 { return 0, s.index.surface.items.len }
	start := int(s.id) - 1
	region := s.index.surface.origins[start].range
	end := s.index.surface.partition(region.end, false)
	return start, end
}

pub fn (s &Region) region() ?Span {
	if s.id == 0 { return none }
	return s.index.surface.origins[int(s.id) - 1].range
}

pub fn (s &Region) enclosing(range Span) ?&Body {
	for body in s.bodies {
		if range.start < body.range.start { continue }
		if range.end <= body.range.end { return body }
	}
	return none
}

pub fn (s &Region) local(symbol SymbolId) ?LocalSource {
	if symbol.kind != .local {
		return none
	}
	body := Body.at(s.bodies, symbol.owner)?
	if symbol.slot < 0 || symbol.slot >= body.locals.len {
		return none
	}
	return LocalSource{body, LocalId{symbol.slot}}
}

struct BodyOrigin {}

pub struct BodySource {
	origin &BodyOrigin = &BodyOrigin{}
pub:
	tree &Tree @[required]
}

@[params]
pub struct RegionInputs {
pub:
	control Control
	source  ?BodySource
	regions []&Region
}

pub interface DeclarationVisitor {
mut:
	visit(header DeclarationHeader, owner ItemId) !Span
}

type BodyRanges = []Span

fn (mut ranges BodyRanges) covering(start int) ?Span {
	for ranges.len > 0 {
		body := ranges.last()
		if start < body.start { break }
		if start < body.end { return body }
		ranges.delete_last()
	}
	return none
}

pub fn (index &Index) walk(root Element, control Control,
	mut visitor DeclarationVisitor) !BodyId {
	mut id := BodyId(0)
	mut nodes := root.walk()
	mut consumed := BodyRanges{}
	region := Span{root.start, root.end}
	first := index.surface.partition(region.start, false)
	last := index.surface.partition(region.end, true)
	for slot := first; slot < last; slot++ {
		control.check()!
		range := index.surface.origins[slot].range
		if range.end > root.end {
			continue
		}
		kind := index.surface.items[slot].kind
		exact := range.start == root.start && range.end == root.end
		if exact && kind == root.kind {
			id = BodyId(slot + 1)
		}
		if body := consumed.covering(range.start) {
			slot = index.surface.partition(body.end, false) - 1
			continue
		}
		node := nodes.at_offset(range.start, kind) or { continue }
		span := visitor.visit(DeclarationHeader{node}, index.id(slot))!
		if span.end > span.start { consumed << span }
	}
	if root.kind != .root && id == 0 {
		return error('syntax region does not belong to declaration index')
	}
	control.check()!
	return id
}

struct RegionBuilder {
	index &Index @[required]
mut:
	work      &BodyLowering
	input     ?&BodyOrigin
	covered   BodyRanges
	previous  []&Body
	bodies    []&Body
	fragments []HeaderFragment
}

fn (mut b RegionBuilder) reuse(root Element, inputs &RegionInputs) {
	source := inputs.source or { return }
	if voidptr(source.tree) != voidptr(root.tree) { return }
	b.input = source.origin
	for seed in inputs.regions {
		origin := seed.input or { continue }
		if voidptr(origin) != voidptr(source.origin) { continue }
		if voidptr(seed.index) != voidptr(b.index) { continue }
		if b.previous.len > 0 && seed.id <= b.previous.last().owner.ordinal {
			continue
		}
		b.previous << seed.bodies
	}
}

fn (mut s RegionBuilder) visit(header DeclarationHeader, owner ItemId) !Span {
	refs := HeaderRefs.lower(header)
	if refs.sites.len > 0 { s.fragments << HeaderFragment{owner, refs} }
	if s.covered.covering(header.syntax.start) != none { return Span{} }
	body := Body.at(s.previous, owner) or {
		s.work.body(header.syntax, owner) or { return Span{} }
	}
	s.bodies << body
	s.covered << body.range
	return Span{}
}

pub fn (index &Index) lower(root Element, inputs RegionInputs) !Region {
	mut buffer := BodyLowering{}
	return buffer.lower(index, root, inputs)
}

pub fn (mut buffer BodyLowering) lower(index &Index, root Element,
	inputs RegionInputs) !Region {
	control := inputs.control
	buffer.control = control
	mut lowering := RegionBuilder{ index: index, work: &buffer }
	lowering.reuse(root, inputs)
	id := index.walk(root, control, mut lowering)!
	return Region{
		index:     index
		input:     lowering.input
		id:        id
		fragments: lowering.fragments
		bodies:    lowering.bodies
	}
}

pub fn (index &Index) fragment_body(root Element, start int, at int,
	control Control) ?&Body {
	mut buffer := BodyLowering{ control: control }
	mut walk := root.walk()
	for {
		node := walk.enclosing(at, at)?
		if SurfaceNode.of(node.kind) != .region { continue }
		offset := start + node.start
		slot := index.surface.partition(offset, false)
		origin := index.surface.origins[slot] or { continue }
		if origin.range.start != offset { continue }
		if index.surface.items[slot].kind != node.kind { continue }
		if body := buffer.body(node, index.id(slot)) { return body }
	}
	return none
}

pub fn (mut l BodyLowering) body(node Element, owner ItemId) ?&Body {
	region := match node.kind {
		.function_declaration, .function_expression, .interface_method,
		.foreign_function {
			node.lookup(.block)?
		}
		.enum_declaration { node.lookup(.member_list)? }
		.const_declaration, .global_binding,
		.field_declaration, .embedded_type {
			mut values := node.after(.assign)?
			values.node()?
		}
		else { return none }
	}
	root := LexicalScope{ parent: root_scope, boundary: root_scope }
	l.BodyDetails = BodyDetails{ scopes: [root] }
	l.required.clear()
	l.functions.clear()
	l.frames.clear()
	l.value_steps.clear()
	l.binding_values.clear()
	l.checks.clear()
	l.locals.clear()
	l.references.clear()
	l.local_sites.clear()
	l.reference_sites.clear()
	if callable := Function.cast(node) {
		l.parameters(node, root_scope)
		l.arguments(callable, root_scope, root_scope)
	}
	if !l.run(region) { return none }
	return l.build(owner, Span{region.start, region.end})
}
