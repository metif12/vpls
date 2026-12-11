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
		head := value.head
		alias := head is Nominal && (head as Nominal).kind == .alias
		if !alias {
			fact.alias = .valid
			break
		}
		next := (head as Nominal).owner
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
			nominal := typ.nominal() or { return typ }
			owner := nominal.alias_owner() or { return typ }
			typ = w.alias_type(owner)?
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
