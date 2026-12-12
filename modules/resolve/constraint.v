module resolve

import modules.ast { DeclarationKind }
import modules.hir { TypeHint, ResultTypes, ItemId, SymbolId }
import modules.sequence { sort_unique }

enum BoundCheck {
	instance
	receiver
	partial
	template
}

fn (env TypeEnvironment) substitute(bindings TypeBindings,
	params &hir.TypeParameters) ?&Substitution {
	owner := env.context.index.id(env.context.slot)
	args := &Substitution{bindings, owner}
	if params.bounds.len == 0 || env.mode == .template { return args }
	mut facts := env.world.facts
	if owner in facts.checking_bounds { return none }
	facts.checking_bounds << owner
	defer { facts.checking_bounds.delete_last() }
	proof := TypeEnvironment{ ...env, substitution: args, mode: .template }
	for slot, hint in params.bounds {
		bound := hint or { continue }
		value := args.types[slot]
		if value == none && env.mode != .instance { continue }
		actual := value or { return none }
		expected := proof.instantiate(bound)?
		TypePair{expected, actual}.check_bound(env.world)?
	}
	return args
}

fn (w &World) bound(symbol SymbolId) ?ValueType {
	env := w.type_scope(symbol.owner, none, .template)?
	params := env.context.item().parameters?
	hint := params.bounds[symbol.slot] or { return none }
	return env.instantiate(hint)
}

fn (p TypePair) check_bound(world &World) ? {
	expected, actual := p.left, p.right
	if actual.same(expected) { return }
	mut witness := actual
	parameter := actual.head
	if parameter is SymbolId {
		if actual.shape.head() != .nominal { return none }
		witness = world.bound(parameter)?
		if witness.same(expected) { return }
		if witness.nominal()?.kind != .interface_type { return none }
	}
	if expected.shape.head() != .nominal { return none }
	head := expected.nominal()?
	args := expected.arguments
	if head.kind == .interface_type {
		contract := world.contract(head.owner, args)?
		if contract.members.len == 0 { return }
		contract.implementation(witness, none)?
		return
	}
	if parameter is SymbolId { return none }
	if head.kind == .aggregate {
		if args != none { return none }
		fit := p.embedding(world)
		if fit != .compatible { return none }
		return
	}
	env := world.type_scope(head.owner, args, .template)?
	choices := env.context.item().choices?
	for option in env.arguments(choices) {
		member := option or { continue }
		if member.same(actual) { return }
	}
	return none
}

struct Requirement {
	name      string
	kind      DeclarationKind
	context   TypeContext
	arguments ?&Substitution
}

fn (r &Requirement) resolve(world &World, receiver ValueType) ?Definition {
	owner := receiver.nominal()?
	use := MemberUse{.contract, r.kind, r.kind}
	root := world.member_scope(owner.owner)?
	lookup := MemberLookup{
		MemberUse: use
		world:     world
		root:      root
		arguments: receiver.arguments
		reach:     .promoted
		base:      receiver
	}
	member := lookup.select(r.name, .resolve).member?
	found := world.type_scope(member.id.owner, member.arguments, .template)?
	spec := TypeEnvironment{
		...found
		context:      r.context
		substitution: r.arguments
	}
	if r.kind == .field {
		mutable := r.context.item().modifiers.has(.mutable)
		if mutable && !member.modifiers.has(.mutable) { return none }
	} else {
		spec.check_method(found)?
		if r.context.item().returns != .typed { return member.Definition }
	}
	spec.check_result(found)?
	return member.Definition
}

fn (spec TypeEnvironment) check_method(found TypeEnvironment) ? {
	method := spec.context.item()
	item := found.context.item()
	if !method.accepts_method_shape(item) { return none }
	if item.parameters?.names.len > 0 {
		args := found.substitution?
		if args.types.any(it == none) { return none }
	}
	for slot, formal in method.formals {
		candidate := item.formals[slot]
		if formal.passing != candidate.passing { return none }
		spec.check_hint(formal.typ, found, candidate.typ)?
	}
}

fn (spec TypeEnvironment) check_result(found TypeEnvironment) ? {
	left := spec.context.item()
	right := found.context.item()
	parts := left.typ[ResultTypes]() or {
		hint := left.typ[TypeHint]()?
		return spec.check_hint(hint, found, right.typ[TypeHint]())
	}
	actual := right.typ[ResultTypes]()?
	want := CallResults{spec, parts, parts.layer}
	got := CallResults{found, actual, actual.layer}
	if !want.same(got) { return none }
}

fn (e TypeEnvironment) check_hint(left ?&TypeHint, other TypeEnvironment,
	right ?&TypeHint) ? {
	expected := e.instantiate(left?)?
	actual := other.instantiate(right?)?
	if !expected.same(actual) { return none }
}

struct InterfaceContract {
	world &World
mut:
	members []Requirement
}

fn (w &World) contract(owner ItemId, args ?&Substitution) ?InterfaceContract {
	e := w.type_scope(owner, args, .template)?
	root := w.member_scope(owner)?
	mut contract := InterfaceContract{ world: w }
	contract.include(e)?
	mut members := w.facts.members
	inherited := members.promoted(root, .methods, w.control)?
	for slot in inherited {
		parent := members.scopes[slot].owner
		env := w.type_scope(parent, none, .template)?
		contract.include(env)?
	}
	return contract
}

fn (mut c InterfaceContract) include(environment TypeEnvironment) ? {
	index := environment.context.index
	if environment.context.item().modifiers.has(.incomplete) { return none }
	for slot in index.children(environment.context.slot, c.world.control) {
		context := TypeContext{slot, environment.context.nearest, index}
		c.require(context, environment.substitution)?
	}
	if c.world.control.checkpoint(0) { return none }
}

fn (mut c InterfaceContract) require(context TypeContext, args ?&Substitution) ? {
	item := context.item()
	if item.kind == .embedded_type { return }
	if item.modifiers.has(.conditional) || item.names.len == 0 { return none }
	kind := DeclarationKind.from(item.kind)?
	if kind !in [.field, .method] { return none }
	if item.parameters?.names.len != 0 { return none }
	for spelling in item.names {
		name := kind.member_name(spelling)
		c.members << Requirement{name, kind, context, args}
	}
}

type ContractSelection = hir.ItemId | hir.SymbolId

fn (s ContractSelection) matches(member &Requirement, found Definition) bool {
	return match s {
		hir.SymbolId { found.id == s }
		hir.ItemId {
			context := member.context
			required := context.index.id(context.slot)
			found.modifiers.has(.method) && required == s
		}
	}
}

fn (c &InterfaceContract) implementation(actual ValueType,
	selection ?ContractSelection) ?ItemId {
	if actual.shape.dereferenced().head() != .nominal { return none }
	mut selected := ?ItemId(none)
	for slot in 0 .. c.members.len {
		if c.world.control.checkpoint(slot) { return none }
		member := &c.members[slot]
		found := member.resolve(c.world, actual)?
		target := selection or { continue }
		if target.matches(member, found) { selected = found.id.owner }
	}
	if selection != none { return selected }
	return actual.nominal()?.owner
}

fn (c &InterfaceContract) implementations(method ?ItemId,
	excluding []InterfaceContract) ![]ItemId {
	types := c.world.catalog()!
	control := c.world.control
	mut selection := ?ContractSelection(none)
	if id := method { selection = ContractSelection(id) }
	mut ids := []ItemId{}
	for slot in types.candidates(c) {
		control.poll(0)!
		value := types.concrete[slot].value()
		matched := c.implementation(value, selection) or { continue }
		if excluding.any(it.implementation(value, none) != none) { continue }
		ids << matched
	}
	sort_unique(mut ids)
	control.poll(0)!
	return ids
}

fn (p TypePair) embedding(world &World) hir.Compatibility {
	base := p.left.nominal() or { return .unknown }
	head := p.right.nominal() or { return .mismatch }
	if p.right.shape.head() != .nominal || head.kind != .aggregate {
		return .mismatch
	}
	root := world.member_scope(head.owner) or { return .unknown }
	mut members := world.facts.members
	inherited := members.promoted(root, .fields, world.control)
	slots := inherited or { return .unknown }
	found := slots.any(members.scopes[it].Nominal == base)
	return if found { .compatible } else { .mismatch }
}
