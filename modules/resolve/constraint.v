module resolve

import modules.hir { Item }

enum BoundCheck {
	instance
	receiver
	template
}

fn (env TypeEnvironment) substitute(bindings TypeBindings,
	params &hir.TypeParameters) ?&Substitution {
	owner := env.context.index.id(env.context.slot)
	args := &Substitution{bindings, owner}
	if params.bounds.len == 0 || env.mode == .template { return args }
	proof := TypeEnvironment{ ...env, substitution: args, mode: .template }
	for slot, hint in params.bounds {
		bound := hint or { continue }
		value := args.types[slot]
		if value == none && env.mode == .receiver { continue }
		actual := value or { return none }
		expected := proof.instantiate(bound)?
		if !env.world.satisfies(actual, expected) { return none }
	}
	return args
}

fn (w &World) bound(symbol TypeParameter) ?ValueType {
	env := w.type_scope(symbol.owner, none, .template)?
	params := env.context.item().parameters?
	hint := params.bounds[symbol.slot] or { return none }
	return env.instantiate(hint)
}

fn (w &World) satisfies(actual ValueType, expected ValueType) bool {
	if actual.same(expected) { return true }
	parameter := actual.head
	if parameter is TypeParameter {
		if actual.shape.head() != .nominal { return false }
		declared := w.bound(parameter) or { return false }
		return declared.same(expected)
	}
	if expected.shape.head() != .nominal { return false }
	head := expected.nominal() or { return false }
	if head.kind == .aggregate {
		if expected.arguments != none { return false }
		return w.embeds(actual, head)
	}
	args := expected.arguments
	check := w.type_scope(head.owner, args, .template) or { return false }
	choices := check.context.item().choices or {
		return head.kind == .interface_type && check.fields(actual)
	}
	for option in check.arguments(choices) {
		member := option or { continue }
		if member.same(actual) { return true }
	}
	return false
}

fn (e TypeEnvironment) fields(actual ValueType) bool {
	index := e.context.index
	parent := e.context.slot
	caller := e.world.scope(index.file) or { return false }
	lookup := MemberLookup.from(actual, e.world, caller.module, .value)
	for slot in parent + 1 .. index.surface.items.len {
		if e.world.control.checkpoint(slot) { return false }
		item := index.surface.items[slot]
		if item.parent < parent { break }
		if item.parent != parent { continue }
		if item.kind != .field_declaration { return false }
		if item.modifiers.has(.conditional) { return false }
		fields := lookup or { return false }
		if !e.matches_fields(fields, item) { return false }
	}
	return true
}

fn (e TypeEnvironment) matches_fields(lookup MemberLookup, spec &Item) bool {
	hint := spec.typ or { return false }
	expected := e.instantiate(hint) or { return false }
	query := MemberQuery{ ...lookup.base, secondary: .field }
	fields := MemberLookup{ ...lookup, base: query }
	for name in spec.names {
		member := fields.named(name) or { return false }
		writable := member.modifiers.has(.mutable)
		if spec.modifiers.has(.mutable) && !writable { return false }
		owner := member.id.owner
		args := member.arguments
		env := e.world.type_scope(owner, args, .template) or { return false }
		typ := env.context.item().typ or { return false }
		found := env.instantiate(typ) or { return false }
		if !expected.same(found) { return false }
	}
	return true
}

fn (w &World) embeds(value ValueType, base Nominal) bool {
	if value.shape.head() != .nominal { return false }
	head := value.nominal() or { return false }
	if head.kind != .aggregate { return false }
	root := w.member_scope(head.owner) or { return false }
	mut members := w.facts.members
	group := members.scopes[root].embedding or { return false }
	if group.invalid { return false }
	slots := members.promoted(root, false, group, w.control) or {
		return false
	}
	for slot in slots {
		if members.scopes[slot].Nominal == base { return true }
	}
	return false
}
