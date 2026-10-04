module resolve

import modules.hir { Index, ItemId, TypeShape, ValueUse }

@[noinit]
struct ValueType {
	nominal Nominal   @[required]
	shape   TypeShape @[required]
}

fn (t ValueType) project(use ValueUse) ?ValueType {
	return ValueType{t.nominal, t.shape.project(use)?}
}

struct ValueFact {
	owner ItemId
	typ   ValueType
}

fn (f ValueFact) declared_alias(index &Index) ?ValueFact {
	item := index.item(f.owner)?
	return if item.kind == .type_declaration { f } else { none }
}

struct ValueTypes {
	facts []ValueFact
}

fn (t &ValueTypes) get(owner ItemId) ?ValueType {
	slot := t.find(owner)?
	return t.facts[slot].typ
}

fn (t &ValueTypes) find(owner ItemId) ?int {
	facts := t.facts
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
	return start
}
