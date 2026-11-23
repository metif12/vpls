module hir

import modules.task { Control }
import modules.ast { Function }
import modules.syntax { Element, Tree, Walk }

@[noinit]
pub struct TypeFragment {
pub:
	owner      ItemId   @[required]
	references TypeRefs @[required]
}

@[heap; noinit]
pub struct Region {
	input ?&BodyOrigin
pub:
	id        BodyId
	index     &Index @[required]
	fragments []TypeFragment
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

struct RegionWalk {
mut:
	nodes   Walk
	covered []Span
}

fn (mut w RegionWalk) declaration(kind syntax.Kind, range Span) ?Element {
	for w.covered.len > 0 {
		prior := w.covered.last()
		if range.start < prior.start { break }
		if range.start < prior.end { return none }
		w.covered.delete_last()
	}
	w.nodes.skip_before(range.start)
	mut node := w.nodes.seek(kind)?
	for node.start != range.start { node = w.nodes.seek(kind)? }
	return node
}

struct RegionBuilder {
	index &Index @[required]
mut:
	work      &BodyBuffer
	input     ?&BodyOrigin
	previous  []&Body
	fragments []TypeFragment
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

fn (mut s RegionBuilder) append(owner ItemId, refs TypeRefs) {
	if refs.sites.len == 0 {
		return
	}
	s.fragments << TypeFragment{owner, refs}
}

fn (mut s RegionBuilder) collect(node Element, owner ItemId) ?&Body {
	function := Function.cast(node)
	if callable := function {
		s.append(owner, TypeRefs.lower(callable))
	} else {
		types := node.lookup(.implements_clause) or { node }
		for typ in ast.Children.new[ast.TypeRef](types) {
			s.append(owner, TypeRefs.lower(typ))
		}
	}
	if s.previous.len > 0 {
		if cached := Body.at(s.previous, owner) { return cached }
	}
	region := match node.kind {
		.function_declaration, .function_expression, .interface_method,
		.foreign_function {
			node.lookup(.block)?
		}
		.enum_declaration { node.lookup(.member_list)? }
		.const_declaration, .global_binding, .field_declaration {
			mut values := node.after(.assign)?
			values.node()?
		}
		else { return none }
	}
	root := root_scope
	count := region.walk().count(.identifiers, s.work.control)
	mut l := BodyLowering{
		work:       s.work
		references: []Reference{cap: count}
	}
	l.reference_sites.spans = []Span{cap: count}
	if callable := function {
		l.parameters(node, root)
		l.arguments(callable, root, root)
	}
	return l.build(region, owner)
}
