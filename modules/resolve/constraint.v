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
		if !env.world.satisfies(actual, expected) { return none }
	}
	return args
}

fn (w &World) bound(symbol SymbolId) ?ValueType {
	env := w.type_scope(symbol.owner, none, .template)?
	params := env.context.item().parameters?
	hint := params.bounds[symbol.slot] or { return none }
	return env.instantiate(hint)
}

fn (w &World) satisfies(actual ValueType, expected ValueType) bool {
	if actual.same(expected) { return true }
	mut witness := actual
	parameter := actual.head
	if parameter is SymbolId {
		if actual.shape.head() != .nominal { return false }
		declared := w.bound(parameter) or { return false }
		if declared.same(expected) { return true }
		base := declared.nominal() or { return false }
		if base.kind != .interface_type { return false }
		witness = declared
	}
	if expected.shape.head() != .nominal { return false }
	head := expected.nominal() or { return false }
	if parameter is SymbolId && head.kind != .interface_type {
		return false
	}
	if head.kind == .aggregate {
		if expected.arguments != none { return false }
		return w.embeds(actual, head)
	}
	args := expected.arguments
	if head.kind == .interface_type {
		contract := w.contract(head.owner, args) or { return false }
		if contract.members.len == 0 { return true }
		return contract.implementation(witness, none) != none
	}
	check := w.type_scope(head.owner, args, .template) or { return false }
	choices := check.context.item().choices or { return false }
	for option in check.arguments(choices) {
		member := option or { continue }
		if member.same(actual) { return true }
	}
	return false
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
	member := lookup.select(r.name, false).member?
	found := world.type_scope(member.id.owner, member.arguments, .template)?
	return if r.matches(found) { member.Definition } else { none }
}

fn (r &Requirement) matches(found TypeEnvironment) bool {
	e := TypeEnvironment{
		...found
		context:      r.context
		substitution: r.arguments
	}
	spec := r.context.item()
	item := found.context.item()
	mutable := spec.modifiers.has(.mutable)
	if r.kind == .field {
		if mutable && !item.modifiers.has(.mutable) { return false }
		return e.same_hint(spec.typ[TypeHint](), found, item.typ[TypeHint]())
	}
	if !spec.accepts_method_shape(item) { return false }
	params := item.parameters or { return false }
	if params.names.len > 0 {
		args := found.substitution or { return false }
		if args.types.any(it == none) { return false }
	}
	for slot, formal in spec.formals {
		candidate := item.formals[slot]
		if formal.passing != candidate.passing { return false }
		if !e.same_hint(formal.typ, found, candidate.typ) { return false }
	}
	if spec.returns != .typed { return true }
	a := spec.typ[ResultTypes]() or {
		return e.same_hint(spec.typ[TypeHint](), found, item.typ[TypeHint]())
	}
	b := item.typ[ResultTypes]() or { return false }
	left := CallResults{e, a, a.layer}
	right := CallResults{found, b, b.layer}
	return left.same(right)
}

fn (e TypeEnvironment) same_hint(left ?&TypeHint, other TypeEnvironment,
	right ?&TypeHint) bool {
	a := left or { return false }
	b := right or { return false }
	expected := e.instantiate(a) or { return false }
	actual := other.instantiate(b) or { return false }
	return expected.same(actual)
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

fn (c &InterfaceContract) implementations(types &TypeCatalog,
	selection ?ContractSelection, excluding []InterfaceContract) ![]ItemId {
	control := c.world.control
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

fn (w &World) embeds(value ValueType, base Nominal) bool {
	if value.shape.head() != .nominal { return false }
	head := value.nominal() or { return false }
	if head.kind != .aggregate { return false }
	root := w.member_scope(head.owner) or { return false }
	mut members := w.facts.members
	slots := members.promoted(root, .fields, w.control) or { return false }
	return slots.any(members.scopes[it].Nominal == base)
}
