module resolve

import modules.hir {
	TypeClass,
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

@[noinit]
pub struct ReferenceCursor {
pub:
	body &Body
	id   ReferenceId
}

pub fn ReferenceCursor.at(body &Body, offset int) ?ReferenceCursor {
	site := body.reference_sites.at(offset)?
	return ReferenceCursor{body, site.id}
}

fn (s ReferenceCursor) binder(w &World) ?BodyBinder {
	body := s.body
	index := w.scope(body.owner.file)?.index
	if s.id.index < 0 || s.id.index >= body.references.len { return none }
	mut binder := BodyBinder.new(w, body, index)
	binder.inputs_before(s.id.index) or { return none }
	return binder
}

fn (s ReferenceCursor) parameter(entry hir.LocalEntry, name hir.TypeName,
	context TypeContext) ?ValueType {
	if name.qualifier != '' { return none }
	id := s.body.binding(s.id, entry)?
	local := s.body.local(id)
	if local.kind != .type_parameter { return none }
	if local.scope != hir.root_scope { return none }
	symbol := context.parameter(name.name)?
	head := TypeParameter{symbol.owner, symbol.slot}
	return ValueType{ head: head, shape: name.shape }
}

struct BodyBinder {
	world   &World
	body    &Body
	context ?TypeContext
mut:
	receivers []?MemberReceiver
}

fn BodyBinder.new(world &World, body &Body, index &hir.Index) BodyBinder {
	context := TypeContext.from(index, body.owner)
	inputs := []?MemberReceiver{len: body.inputs, init: none}
	return BodyBinder{world, body, context, inputs}
}

fn (mut b BodyBinder) inputs_before(end int) ! {
	for id in b.body.uses() {
		step := id.index
		if step == end { break }
		if b.world.control.checkpoint(step) { return error('request cancelled') }
		if b.body.references[step].input == 0 { continue }
		b.target(id) or { continue }
	}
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
	root := origin.root
	if root is hir.Literal { return MemberReceiver(ValueType.literal(root)) }
	slot := b.body.reference(root as ReferenceId).input
	return b.receivers[slot - 1]
}

fn (mut b BodyBinder) target(id ReferenceId) ?SymbolId {
	reference := b.body.reference(id)
	slot := reference.input - 1
	if reference.kind == .computed {
		if slot >= 0 { b.receivers[slot] = b.compute(b.body.actuals.get(id)?) }
		return none
	}
	if reference.unqualified() { return b.unqualified(id, reference) }
	lookup := b.member(id, reference) or {
		return b.imported(id, reference)
	}
	member := lookup.named(reference.name, false)?
	return b.bind(id, member)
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
	value := b.expected_type(expected)?
	mut typ := b.world.representation(value)?
	if typ.shape.head() != .nominal && expected !is hir.MatchedValue {
		typ = b.world.representation(typ.project(.unwrap)?)?
	}
	if typ.shape.head() != .nominal { return none }
	return typ
}

fn (b &BodyBinder) expected_type(expected hir.ExpectedType) ?ValueType {
	return match expected {
		hir.FunctionResult { b.world.value_type(b.body.owner, none)? }
		ValueOrigin { b.instance(expected)? }
		hir.MatchedValue { b.instance(expected.origin)? }
		hir.ArgumentSlot { b.formal(expected)? }
	}
}

fn (b &BodyBinder) formal(slot hir.ArgumentSlot) ?ValueType {
	callee := b.projected(slot.callee)?
	if callee !is Callable { return none }
	index := b.world.scope(callee.owner.file)?.index
	item := index.item(callee.owner)?
	formal := item.formals[slot.index] or { return none }
	if formal.passing == .variadic { return none }
	hint := formal.typ?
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
	if target.kind == .parameter {
		head := TypeParameter{target.owner, target.slot}
		typ := ValueType{ head: head, shape: body.annotation(id) }
		b.receivers[reference.input - 1] = TypeReceiver{typ}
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

fn (b &BodyBinder) instance(source hir.ArgumentSource) ?ValueType {
	if source !is ValueOrigin { return none }
	value := b.projected(source)?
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

fn (b &BodyBinder) namespace(reference Reference) ?string {
	receiver := reference.operand(b.body)?
	body := b.body
	id_root := receiver.reference()?
	root := body.reference(id_root)
	if !receiver.plain() || root.operand(body) != none {
		return none
	}
	if reference.kind in [.field, .layout_field] {
		return none
	}
	if body.visible(id_root, root.name) != none {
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
	return root.name
}

fn (mut b BodyBinder) imported(id ReferenceId, reference Reference) ?SymbolId {
	alias := b.namespace(reference)?
	found := b.world.qualified(b.body.owner.file, alias, reference.name)
	return b.declaration(id, found, reference.kind)
}

fn (mut b BodyBinder) module_target(id ReferenceId,
	reference Reference) ?SymbolId {
	if reference.kind == .capture {
		return none
	}
	context := b.context?
	name := reference.name
	if symbol := context.parameter(name) { return symbol }
	if name == '_' {
		return none
	}
	typed := reference.kind in [.type_name, .signature_type, .callee]
	if !typed || TypeClass.builtin(name) == none {
		found := b.world.unqualified(context.index.file, name)
		return b.declaration(id, found, reference.kind)
	}
	if reference.input == 0 { return none }
	if reference.kind == .callee {
		formula := b.body.actuals.get(id)?
		inputs := b.body.arguments(formula.range)
		if inputs.len != 1 { return none }
		arg := inputs[0]
		if arg is hir.ArgumentKind && arg == .contextual { return none }
	}
	typ := ValueType{ head: name, shape: b.body.annotation(id) }
	b.receivers[reference.input - 1] = MemberReceiver(TypeReceiver{typ})
	return none
}

fn (mut b BodyBinder) declaration(id ReferenceId, found Resolution,
	kind hir.ReferenceKind) ?SymbolId {
	if found !is Definition { return none }
	definition := found as Definition
	if kind in [.type_name, .signature_type] && !definition.is_type() {
		return none
	}
	return b.bind(id, BoundDefinition{definition, none})
}

fn (mut b BodyBinder) bind(id ReferenceId, target BoundDefinition) SymbolId {
	slot := b.body.reference(id).input
	if slot > 0 { b.receivers[slot - 1] = b.receiver(id, target) }
	return target.id
}

fn (b &BodyBinder) receiver(id ReferenceId, target BoundDefinition) ?MemberReceiver {
	owner := target.id.owner
	args := target.arguments
	if target.kind == .variant { return b.variant(id, owner, args) }
	if target.kind in [.function, .method] {
		return b.callable(id, owner, args)
	}
	if !target.is_type() {
		return MemberReceiver(b.world.value_type(owner, args)?)
	}
	if b.body.reference(id).kind == .callee {
		actual := b.body.actuals.get(id)?
		if actual.range.end - actual.range.start != 1 { return none }
	}
	shape := b.body.annotation(id)
	head := Nominal.from(target.Definition)?
	typ := ValueType{head, shape, args}
	actual := b.body.applications.get(id) or {
		return MemberReceiver(TypeReceiver{typ})
	}
	env := b.type_environment(id)?
	applied := env.apply(typ, env.arguments(actual))?
	return MemberReceiver(TypeReceiver{applied})
}

fn (b &BodyBinder) type_environment(id ReferenceId) ?TypeEnvironment {
	return TypeEnvironment{
		world:   b.world
		context: b.context?
		site:    ReferenceCursor{b.body, id}
	}
}
