module resolve

import modules.syntax { Kind }
import modules.hir { Index, ItemId, TypeShape, ValueUse }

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
