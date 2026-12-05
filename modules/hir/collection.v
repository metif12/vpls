module hir

import modules.ast { KeyValue }
import modules.syntax { Element, Walk }

struct Collection {
	kind  LayerKind
	items Walk
}

fn Collection.read(node Element) ?Collection {
	mut items := node.children()
	match node.kind {
		.array_literal { return Collection{.array, items} }
		.fixed_array_literal {
			inner := items.node()?
			return Collection{.fixed_array, inner.children()}
		}
		.map_expression {
			body := items.node()?
			if body.kind != .construction_body { return none }
			return Collection{.map, body.children()}
		}
		else { return none }
	}
}

fn (c Collection) shape() ?TypeLayer {
	if c.kind == .array { return LayerKind.array }
	if c.kind == .fixed_array { return FixedLength(c.items.count_nodes()) }
	mut entries := c.items
	mut expected := ?Literal(none)
	mut known := true
	for {
		node := entries.node() or { break }
		entry := KeyValue.read(node, .map_entry)?
		literal := Literal.from(entry.key) or {
			known = false
			continue
		}
		if expected != none && expected != literal { return none }
		expected = literal
	}
	if !known { return TypeLayer(LayerKind.map) }
	key := expected or { return TypeLayer(LayerKind.map) }
	typ := key.builtin()
	return TypeLayer(MapKey(typ.shape.label(typ.name)?))
}
