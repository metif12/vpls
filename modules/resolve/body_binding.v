module resolve

import modules.hir {
	Body,
	ItemId,
	NameSite,
	Reference,
	ReferenceId,
	Span,
	SymbolId,
	SymbolReference,
	ValueOrigin,
}

struct BodyBinder {
	world   &World
	body    &Body
	context ?TypeContext
mut:
	receivers []?MemberReceiver
}

fn (mut b BodyBinder) collect(mut out SourceBinder) {
	body := b.body
	for id in body.uses() {
		step := id.index
		if b.world.control.checkpoint(step) {
			return
		}
		use := body.references[step]
		matches := out.name == '' || use.name == out.name
		if !matches && use.input == 0 { continue }
		symbol := b.target(id) or { continue }
		if !matches { continue }
		selection := body.reference_sites.selection(id) or { continue }
		access := use.kind.occurrence()
		reference := symbol.occurrence(body, access) or { continue }
		out.sites << NameSite[SymbolReference]{reference, selection}
	}
}

fn (b &BodyBinder) value(origin ValueOrigin) ?MemberReceiver {
	slot := b.body.reference(origin.reference).input
	return b.receivers[slot - 1]
}

fn (mut b BodyBinder) target(id ReferenceId) ?SymbolId {
	reference := b.body.reference(id)
	if reference.unqualified() { return b.unqualified(id, reference) }
	lookup := b.member(id, reference) or {
		return b.imported(id, reference.operand(b.body)?, reference)
	}
	member := lookup.named(reference.name)?
	return b.definition(id, member, lookup.arguments)
}

fn (b &BodyBinder) member(id ReferenceId, ref Reference) ?MemberLookup {
	receiver := if ref.kind == .implicit_member {
		expected := b.body.expectations.get(id)?
		MemberReceiver(TypeReceiver{b.expected(expected)?})
	} else {
		b.projected(ref.operand(b.body)?)?
	}
	caller := b.world.scope(b.context?.index.file)?
	return MemberLookup.from(receiver, b.world, caller.module, ref.kind)
}

fn (b &BodyBinder) expected(expected hir.ExpectedType) ?ValueType {
	value := match expected {
		hir.FunctionResult { b.world.value_type(b.body.owner, none)? }
		ValueOrigin { b.instance(expected)? }
		hir.MatchedValue { b.instance(expected.origin)? }
		hir.ArgumentSlot { b.formal(expected)? }
	}
	mut typ := b.world.representation(value)?
	if typ.shape.head() != .nominal && expected !is hir.MatchedValue {
		typ = b.world.representation(typ.project(.unwrap)?)?
	}
	if typ.shape.head() != .nominal { return none }
	return typ
}

fn (b &BodyBinder) formal(slot hir.ArgumentSlot) ?ValueType {
	callee := b.projected(slot.callee)?
	if callee !is Callable { return none }
	index := b.world.scope(callee.owner.file)?.index
	item := index.item(callee.owner)?
	hint := item.formals[slot.index] or { return none }
	return b.world.declared_type(index, callee.owner, hint, callee.arguments)
}

fn (b &BodyBinder) variant(id ReferenceId, owner ItemId,
	explicit ?&Substitution) ?MemberReceiver {
	index := b.world.scope(owner.file)?.index
	item := index.item(owner)?
	parent := Nominal{index.id(item.parent), .sum_type}
	mut result := ValueType{parent, hir.nominal_shape, explicit}
	if constraint := b.body.expectations.get(id) {
		subject := b.expected(constraint)?
		if subject.head != result.head { return none }
		if explicit != none && !subject.same(result) { return none }
		result = subject
	}
	if !item.modifiers.has(.payload) { return MemberReceiver(result) }
	return MemberReceiver(VariantConstructor{Callable{owner, result.arguments}})
}

fn (mut b BodyBinder) unqualified(id ReferenceId,
	reference Reference) ?SymbolId {
	body := b.body
	first := body.visible(id, reference.name) or {
		return b.module_target(id, reference)
	}
	local := body.binding(id, first)?
	original := body.original(local)?
	target := b.local_symbol(original)?
	visible := if original == local { target } else { local.symbol(body.owner) }
	if reference.input == 0 {
		return visible
	}
	origin := body.types.get(original) or { return visible }
	projected := b.projected(origin) or { return visible }
	if projected is TypeReceiver { return visible }
	b.receivers[reference.input - 1] = projected
	return visible
}

fn (b &BodyBinder) local_symbol(original hir.LocalId) ?SymbolId {
	body := b.body
	symbol := original.symbol(body.owner)
	local := body.local(original)
	if local.kind == .implicit { return none }
	if local.kind == .pattern {
		origin := body.types.get(original)?
		receiver := b.value(origin)?
		if receiver !is VariantConstructor { return none }
	}
	if local.kind != .type_parameter || local.scope != hir.root_scope {
		return symbol
	}
	context := b.context or { return symbol }
	return context.parameter(local.name) or { symbol }
}

fn (b &BodyBinder) projected(origin ValueOrigin) ?MemberReceiver {
	mut projected := b.value(origin)?
	if origin.plain() { return projected }
	uses := b.body.projections(origin)
	for use in uses {
		projected = b.world.project(projected, use)?
	}
	return projected
}

fn (b &BodyBinder) instance(origin ValueOrigin) ?ValueType {
	value := b.projected(origin)?
	if value is ValueType { return value }
	return none
}

fn (b &BodyBinder) locals(mut out SourceBinder) {
	body := b.body
	for id in body.declarations() {
		selection := body.local_sites.selection(id) or { continue }
		symbol := b.local_symbol(id) or { continue }
		reference := symbol.occurrence(body, .declaration) or { continue }
		out.sites << NameSite[SymbolReference]{reference, selection}
		if out.detail == .names { continue }
		origin := body.types.get(id) or { continue }
		typ := b.instance(origin) or { continue }
		out.inferred << TypedLocal{body, id, typ}
	}
}

fn (mut b BodyBinder) imported(id ReferenceId, receiver hir.ValueOrigin,
	reference Reference) ?SymbolId {
	body := b.body
	root := body.reference(receiver.reference)
	if !receiver.plain() || root.operand(body) != none {
		return none
	}
	if reference.kind in [.field, .layout_field] {
		return none
	}
	if body.visible(receiver.reference, root.name) != none {
		return none
	}
	context := b.context?
	if context.parameter(root.name) != none || root.name in ['C', 'JS', '_'] {
		return none
	}
	shadowed := b.world.lookup(context.index.file, root.name)
	if shadowed != missing_name {
		return none
	}
	found := b.world.qualified(context.index.file, root.name, reference.name)
	return b.declaration(id, found, reference.kind)
}

fn (mut b BodyBinder) module_target(id ReferenceId,
	reference Reference) ?SymbolId {
	if reference.kind == .capture {
		return none
	}
	context := b.context?
	name := reference.name
	if symbol := context.parameter(name) {
		return symbol
	}
	if name == '_' {
		return none
	}
	is_type := reference.kind in [.type_name, .signature_type]
	if is_type && hir.is_builtin_type(name) {
		if reference.input == 0 { return none }
		typ := ValueType{ head: name, shape: b.body.annotation(id) }
		b.receivers[reference.input - 1] = MemberReceiver(TypeReceiver{typ})
		return none
	}
	found := b.world.unqualified(context.index.file, name)
	return b.declaration(id, found, reference.kind)
}

fn (mut b BodyBinder) declaration(id ReferenceId, found Resolution,
	kind hir.ReferenceKind) ?SymbolId {
	if found !is Definition { return none }
	definition := found as Definition
	if kind in [.type_name, .signature_type] && !definition.is_type() {
		return none
	}
	return b.definition(id, definition, none)
}

fn (mut b BodyBinder) definition(id ReferenceId,
	definition Definition, inherited ?&Substitution) ?SymbolId {
	slot := b.body.reference(id).input
	if slot > 0 {
		b.receivers[slot - 1] = b.receiver(id, definition, inherited)
	}
	return definition.id
}

fn (b &BodyBinder) receiver(id ReferenceId, definition Definition,
	inherited ?&Substitution) ?MemberReceiver {
	owner := definition.id.owner
	if definition.kind == .variant { return b.variant(id, owner, inherited) }
	callable := definition.kind in [.function, .method]
	if !callable && !definition.is_type() {
		typ := b.world.value_type(owner, inherited)?
		return MemberReceiver(typ)
	}
	mut args := inherited
	if actual := b.body.applications.get(id) {
		env := b.type_environment(id)?
		types := env.arguments(actual)
		args = b.world.substitution(owner, types)?
	} else if callable && inherited == none {
		args = b.inferred(id, owner)
	}
	if callable { return MemberReceiver(Callable{owner, args}) }
	shape := b.body.annotation(id)
	typ := ValueType{Nominal.from(definition)?, shape, args}
	return MemberReceiver(TypeReceiver{typ})
}

fn (b &BodyBinder) type_environment(id ReferenceId) ?TypeEnvironment {
	return TypeEnvironment{
		world:   b.world
		context: b.context?
		site:    LexicalSite{b.body, id}
	}
}
