module hir

import modules.task { Control }
import modules.ast { Function }
import modules.syntax { Element, Walk }

@[noinit]
pub struct HeaderFragment {
pub:
	owner      ItemId     @[required]
	references HeaderRefs @[required]
}

@[heap; noinit]
pub struct Region {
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

pub interface BodyProvider {
mut:
	body(node Element, owner ItemId) ?&Body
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
		control.poll(0)!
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
	control.poll(0)!
	return id
}

struct RegionBuilder {
mut:
	work      BodyProvider
	covered   BodyRanges
	bodies    []&Body
	fragments []HeaderFragment
}

fn (mut s RegionBuilder) visit(header DeclarationHeader, owner ItemId) !Span {
	refs := HeaderRefs.lower(header)
	if refs.sites.len > 0 { s.fragments << HeaderFragment{owner, refs} }
	if s.covered.covering(header.syntax.start) != none { return Span{} }
	body := s.work.body(header.syntax, owner) or { return Span{} }
	s.bodies << body
	s.covered << body.range
	return Span{}
}

pub fn (index &Index) lower(root Element, control Control) !Region {
	mut bodies := BodyLowering{ control: control }
	return index.region(root, control, mut bodies)
}

pub fn (index &Index) region(root Element, control Control,
	mut bodies BodyProvider) !Region {
	mut lowering := RegionBuilder{ work: bodies }
	id := index.walk(root, control, mut lowering)!
	return Region{
		index:     index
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

pub fn (index &Index) script(root Element, control Control) ?&Body {
	mut lowering := BodyLowering{ control: control }
	owner := ItemId{ Generation: index.Generation }
	return lowering.body(root, owner)
}

pub fn (mut l BodyLowering) body(node Element, owner ItemId) ?&Body {
	region := match node.kind {
		.root { node }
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
	l.local_spans = []NameSite[LocalId]{}
	l.reference_spans = []NameSite[ReferenceId]{}
	l.BodyDetails = BodyDetails{ scopes: [root] }
	l.argument_sites.clear()
	l.required.clear()
	l.functions.clear()
	l.frames.clear()
	l.value_steps.clear()
	l.binding_values.clear()
	l.checks.clear()
	if callable := Function.cast(node) {
		l.parameters(node, root_scope)
		l.arguments(callable, root_scope, root_scope)
	}
	if !l.run(region) { return none }
	return l.build(owner, Span{region.start, region.end})
}
