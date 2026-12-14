module resolve

import modules.hir { ItemId, ValueUse }

enum AliasState {
	unchecked
	checking
	invalid
}

type AliasTarget = AliasState | &TypeFact

const unchecked_alias = AliasTarget(AliasState.unchecked)
const checking_alias = AliasTarget(AliasState.checking)

enum AliasView {
	declared
	resolved
}

enum TypeView {
	value
	receiver
	initializer
}

fn (w &World) alias_type(owner ItemId, view AliasView) ?ValueType {
	mut fact := w.type_fact(owner)?
	initial := fact.value?
	mut trail := []&TypeFact{}
	for fact.alias == unchecked_alias {
		if w.control.checkpoint(trail.len) { break }
		fact.alias = checking_alias
		trail << fact
		value := fact.value or { break }
		next := value.head.alias_owner() or {
			fact.alias = fact
			break
		}
		fact = w.type_fact(next) or { break }
	}
	mut target := fact.alias
	if target == checking_alias { target = AliasState.invalid }
	if w.control.checkpoint(0) { target = unchecked_alias }
	for trail.len > 0 {
		mut prior := trail.pop()
		value := prior.value
		wrapped := value != none && value.shape.head() != .nominal
		if wrapped && target is &TypeFact { target = prior }
		prior.alias = target
	}
	if target !is &TypeFact { return none }
	return if view == .declared { initial } else { target.value }
}

fn (w &World) representation(value ValueType, view TypeView) ?ValueType {
	mut typ := value
	mut borrowed := false
	for {
		layer := typ.shape.head()
		if layer == .nominal {
			owner := typ.head.alias_owner() or { return typ }
			typ = w.alias_type(owner, .resolved)?
			continue
		}
		if view == .receiver && layer == .reference {
			typ = ValueType{ ...typ, shape: typ.shape.dereferenced() }
			continue
		}
		if view != .initializer { return typ }
		if layer == .reference {
			if borrowed { return none }
			borrowed = true
			typ = typ.project(.dereference)?
			continue
		}
		typ = typ.project(.option)?
	}
	return none
}

fn (w &World) constructible(typ ValueType) bool {
	base := w.representation(typ, .value) or { return false }
	if base.shape.head() != .nominal { return true }
	nominal := base.nominal() or { return false }
	return nominal.kind == .aggregate
}

fn (w &World) variant_projection(value VariantConstructor, use ValueUse) ?ValueType {
	if use == .payload {
		return w.value_type(value.owner, value.arguments)
	}
	if use != .call { return none }
	index := w.scope(value.owner.file)?.index
	parent := index.item(value.owner)?.parent
	nominal := Nominal{index.id(parent), .sum_type}
	return ValueType{nominal, hir.nominal_shape, value.arguments}
}
