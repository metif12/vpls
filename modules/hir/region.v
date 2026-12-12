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
	end := s.index.surface.first_at(region.end)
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

pub type BodyRanges = []Span

pub fn (mut r BodyRanges) covers(offset int) bool {
	for r.len > 0 {
		body := r.last()
		if offset < body.end { return offset >= body.start }
		r.delete_last()
	}
	return false
}

pub interface DeclarationVisitor {
mut:
	visit(header DeclarationHeader, owner ItemId) !
}

pub fn (index &Index) walk(root Element, control Control,
	mut query DeclarationVisitor, span Span) !BodyId {
	mut id := BodyId(0)
	mut nodes := root.walk()
	first := index.surface.first_at(span.start)
	last := index.surface.first_at(span.end + int(span.end == root.end))
	for slot in first .. last {
		control.poll(0)!
		range := index.surface.origins[slot].range
		if range.end > root.end { continue }
		kind := index.surface.items[slot].kind
		whole := range == Span{root.start, root.end}
		if whole && kind == root.kind { id = BodyId(slot + 1) }
		node := nodes.at_offset(range.start, kind) or { continue }
		query.visit(DeclarationHeader{node}, index.id(slot))!
	}
	if root.kind != .root && id == 0 {
		return error('syntax region does not belong to declaration index')
	}
	control.poll(0)!
	return id
}

struct RegionBuilder {
	previous map[int]&Body
mut:
	work      &BodyLowering
	covered   BodyRanges
	bodies    []&Body
	fragments []HeaderFragment
}

fn (mut s RegionBuilder) visit(header DeclarationHeader, owner ItemId) ! {
	refs := HeaderRefs.lower(header)
	if refs.sites.len > 0 { s.fragments << HeaderFragment{owner, refs} }
	node := header.syntax
	if s.covered.covers(node.start) { return }
	body := s.previous[owner.ordinal] or {
		s.work.body(node, owner) or { return }
	}
	s.bodies << body
	s.covered << body.range
}

pub fn (index &Index) lower(root Element, control Control) !Region {
	mut work := BodyLowering{ control: control }
	return work.region(index, root, {})
}

pub fn (mut l BodyLowering) region(index &Index, root Element,
	previous map[int]&Body) !Region {
	mut builder := RegionBuilder{ work: &l, previous: previous }
	span := Span{root.start, root.end}
	id := index.walk(root, l.control, mut builder, span)!
	return Region{id, index, builder.fragments, builder.bodies}
}

pub fn (index &Index) fragment_body(root Element, start int, at int,
	control Control) ?&Body {
	mut buffer := BodyLowering{ control: control }
	mut walk := root.walk()
	for {
		node := walk.enclosing(at, at)?
		if SurfaceNode.of(node.kind) != .region { continue }
		offset := start + node.start
		slot := index.surface.first_at(offset)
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
	l.guards.clear()
	l.writes.clear()
	if callable := Function.cast(node) {
		l.parameters(node, root_scope)
		l.arguments(callable, root_scope, root_scope)
	}
	if !l.run(region) { return none }
	return l.build(owner, Span{region.start, region.end})
}
