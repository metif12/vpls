module resolve

import modules.hir { ItemId, ValueUse }

enum AliasState {
	unchecked
	checking
	valid
	invalid
}

fn (w &World) alias_type(owner ItemId) ?ValueType {
	mut fact := w.type_fact(owner)?
	initial := fact.value?
	mut trail := []&TypeFact{}
	for fact.alias == .unchecked {
		if w.control.checkpoint(trail.len) { break }
		fact.alias = .checking
		trail << fact
		value := fact.value or { break }
		next := value.nominal.alias_owner() or {
			fact.alias = .valid
			break
		}
		fact = w.type_fact(next) or { break }
	}
	state := if w.control.checkpoint(0) {
		AliasState.unchecked
	} else if fact.alias == .valid {
		AliasState.valid
	} else {
		AliasState.invalid
	}
	for mut visited in trail { visited.alias = state }
	return if state == .valid { initial } else { none }
}

fn (w &World) representation(value ValueType) ?ValueType {
	mut typ := value
	for typ.shape.head() == .nominal {
		owner := typ.nominal.alias_owner() or { break }
		typ = w.alias_type(owner)?
	}
	return typ
}

fn (w &World) project(receiver MemberReceiver, use ValueUse) ?MemberReceiver {
	typ := receiver.typ
	if typ.nominal.kind == .variant {
		owner := typ.nominal.owner
		if use == .payload {
			return MemberReceiver{w.value_type(owner)?, .instance}
		}
		if use != .call { return none }
		index := w.scope(owner.file)?.index
		parent := index.item(owner)?.parent
		nominal := Nominal{index.id(parent), .sum_type}
		return MemberReceiver{ValueType{nominal, hir.nominal_shape}, .instance}
	}
	if receiver.kind == .instance {
		projected := w.project_type(typ, use)?
		return MemberReceiver{projected, .instance}
	}
	if use in [.application, .specialize] { return receiver }
	if receiver.kind == .callable && use != .call { return none }
	if receiver.kind == .type_name && use !in [.typed, .construct] {
		return none
	}
	if use == .construct {
		base := w.representation(typ)?
		if base.shape.head() == .nominal && base.nominal.kind != .aggregate {
			return none
		}
	}
	return MemberReceiver{typ, .instance}
}

fn (w &World) project_type(value ValueType, use ValueUse) ?ValueType {
	if value.nominal.kind != .alias || use == .address {
		return value.project(use)
	}
	typ := w.representation(value)?
	indexing := use in [.index, .application, .checked_index]
	if !indexing || typ.shape.head() != .reference {
		return typ.project(use)
	}
	pointee := typ.project(.dereference)?
	target := w.representation(pointee)?
	return match target.shape.head() {
		.array, .fixed_array, .map { target.project(use) }
		else { pointee }
	}
}
