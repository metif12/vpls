module resolve

import modules.syntax { Kind }
import modules.hir { Index, ItemId, TypeHint, TypeShape, ValueUse }

enum NominalKind as u8 {
	aggregate
	alias
	enumeration
	interface_type
}

fn NominalKind.owner(kind Kind) ?NominalKind {
	return match kind {
		.enum_declaration { NominalKind.enumeration }
		.type_declaration { NominalKind.alias }
		.struct_declaration, .union_declaration { NominalKind.aggregate }
		.interface_declaration { NominalKind.interface_type }
		else { none }
	}
}

enum ReceiverKind as u8 {
	type_name
	instance
	callable
}

@[noinit]
struct MemberReceiver {
	typ  ValueType    @[required]
	kind ReceiverKind @[required]
}

@[noinit]
struct Nominal {
	owner ItemId      @[required]
	kind  NominalKind @[required]
}

fn Nominal.from(definition Definition) ?Nominal {
	kind := match definition.kind {
		.structure, .union_type { NominalKind.aggregate }
		.type_alias { NominalKind.alias }
		.enumeration { NominalKind.enumeration }
		.interface_type { NominalKind.interface_type }
		else { return none }
	}
	return Nominal{definition.id.item, kind}
}

fn (n Nominal) alias_owner() ?ItemId {
	return if n.kind == .alias { n.owner } else { none }
}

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

fn (t ValueTypes) get(owner ItemId) ?ValueType {
	slot := t.find(owner)?
	return t.facts[slot].typ
}

fn (t ValueTypes) find(owner ItemId) ?int {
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

fn (w &World) value_types(index &Index) ValueTypes {
	mut facts := []ValueFact{}
	for slot, hint in index.surface.types {
		fact := w.type_fact(index, slot, hint) or { continue }
		facts << ValueFact{ ...fact }
	}
	facts.sort(a.owner < b.owner)
	return ValueTypes{facts}
}

fn (w &World) type_fact(index &Index, slot int, hint TypeHint) ?ValueFact {
	if hint.qualifier.len == 0 && hint.name in builtin_types {
		return none
	}
	owner := index.ids[slot]
	context := TypeContext.from(index, owner) or { return none }
	item := index.surface.items[slot]
	if item.kind == .type_declaration && context.slots.len > 0 {
		return none
	}
	nominal := w.nominal_type(context, hint)?
	typ := ValueType{nominal, hint.shape}
	return ValueFact{owner, typ}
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
