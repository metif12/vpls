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

enum TypeView {
	value
	receiver
	initializer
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

fn (s FileScope) project(receiver MemberReceiver,
	use ValueUse) ?MemberReceiver {
	w := s.world
	if receiver is hir.Never { return receiver }
	if receiver is CallResults {
		if !receiver.layer.unwraps(use) { return none }
		return MemberReceiver(CallResults{ ...receiver, layer: .nominal })
	}
	if receiver is ValueType {
		if use == .function { return TypedCall{ result: receiver } }
		return MemberReceiver(s.project_type(receiver, use)?)
	}
	if receiver is VariantConstructor {
		return MemberReceiver(w.variant_projection(receiver, use)?)
	}
	if use in [.application, .specialize] { return receiver }
	if receiver is TypedCall {
		if use != .call { return none }
		return MemberReceiver(receiver.result?)
	}
	if receiver is Callable {
		if use != .call { return none }
		return receiver.result(w)
	}
	typ := (receiver as TypeReceiver).ValueType
	if use == .call { return MemberReceiver(typ) }
	if use !in [.typed, .construct] { return none }
	if use == .construct && !w.constructible(typ) { return none }
	return MemberReceiver(typ)
}

fn (s FileScope) iterator_element(value ValueType) ?ValueType {
	w := s.world
	base := w.representation(value, .receiver)?
	if element := base.project(.iteration) { return element }
	lookup := s.members(value, .callee)?
	method := lookup.find(.method, 'next').member?
	owner := method.id.owner
	item := w.scope(owner.file)?.index.item(owner)?
	if item.formals.len > 0 { return none }
	args := method.arguments
	if args == none && item.parameters?.names.len > 0 { return none }
	if args != none && args.types.any(it == none) { return none }
	result := w.value_type(owner, args)?
	return result.project(.option)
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

fn (s FileScope) project_type(value ValueType, use ValueUse) ?ValueType {
	if use == .iteration { return s.iterator_element(value) }
	w := s.world
	nominal := value.nominal() or { return value.project(use) }
	if nominal.kind != .alias || use == .address {
		return value.project(use)
	}
	typ := w.representation(value, .value)?
	indexing := use in [.index, .application, .checked_index]
	if !indexing || typ.shape.head() != .reference {
		return typ.project(use)
	}
	pointee := typ.project(.dereference)?
	target := w.representation(pointee, .value)?
	return match target.shape.head() {
		.array, .fixed_array, .map { target.project(use) }
		else { pointee }
	}
}
