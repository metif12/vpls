module resolve

import modules.hir { Index, ItemId, TypeHint }

struct ValueFact {
	owner ItemId
	typ   ValueType
}

struct ValueTypes {
	facts []ValueFact
}

fn ValueTypes.new(world &World, index &Index) ValueTypes {
	mut facts := []ValueFact{}
	for slot, hint in index.surface.types {
		if hint.qualifier.len == 0 && hint.name in builtin_types {
			continue
		}
		owner := index.ids[slot]
		context := TypeContext.from(index, owner) or { continue }
		typ := world.nominal_type(context, hint) or { continue }
		facts << ValueFact{owner, ValueType{typ, hint.shape}}
	}
	facts.sort(a.owner < b.owner)
	return ValueTypes{facts}
}

fn (w &World) value_type(owner ItemId) ?ValueType {
	file := w.files[owner.file] or { return none }
	facts := file.types.facts
	mut start := 0
	mut end := facts.len
	for start < end {
		middle := start + (end - start) / 2
		past := facts[middle].owner < owner
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	if start == facts.len || facts[start].owner != owner {
		return none
	}
	return facts[start].typ
}

fn (w &World) nominal_type(context TypeContext, hint TypeHint) ?Nominal {
	if hint.name in context.slots && hint.qualifier.len == 0 {
		return none
	}
	if hint.qualifier in context.slots || hint.qualifier in ['C', 'JS'] {
		return none
	}
	if hint.qualifier.len > 0 {
		shadowed := w.lookup(context.file, hint.qualifier)
		if !shadowed.complete || shadowed.definitions.len > 0 {
			return none
		}
	}
	found := if hint.qualifier.len == 0 {
		w.unqualified(context.file, hint.name)
	} else {
		w.qualified(context.file, hint.qualifier, hint.name)
	}
	if !found.complete || found.definitions.len != 1 {
		return none
	}
	return Nominal.from(found.definitions[0])
}
