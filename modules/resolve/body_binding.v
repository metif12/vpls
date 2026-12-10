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

struct ReceiverSlot {
mut:
	value ?MemberReceiver
}

type ReceiverSlots = []ReceiverSlot

type ReceiverStore = ReceiverSlots | &ReceiverQuery

struct BodyBinder {
	FileScope
	body          &Body
	context       ?TypeContext
	values        ReceiverStore
	instance_args ?&Substitution
}

fn (b &BodyBinder) references(template bool, mut out SourceBinder) {
	body := b.body
	name := out.name
	if name != '' && !body.references.any(it.identifier() == name) { return }
	for id in body.uses() {
		if b.world.control.checkpoint(id.index) { return }
		use := body.reference(id)
		matches := name == '' || use.identifier() == name
		if !matches && body.inputs.slot(id) == none { continue }
		target := b.symbol(id)
		if !matches { continue }
		selection := body.reference_sites.selection(id) or { continue }
		if target == none && template && !use.unqualified() {
			cursor := ReferenceCursor{body, id}
			out.dependent << MemberSite{cursor, selection}
		}
		symbol := target or { continue }
		access := use.occurrence(body)
		ref := symbol.occurrence(body, access) or { continue }
		out.sites << NameSite[SymbolReference]{ref, selection}
	}
}

fn (b &BodyBinder) output(id ReferenceId) ?&ReceiverSlot {
	store := &b.values
	if store is &ReceiverQuery {
		active := store.active?
		if active != id { return none }
		return &store.output
	}
	slot := b.body.inputs.slot(id)?
	slots := store as ReceiverSlots
	return &slots[slot]
}

fn (b &BodyBinder) value(root hir.ValueRoot) ?MemberReceiver {
	if root is hir.Never { return MemberReceiver(root) }
	if root is hir.Literal { return MemberReceiver(ValueType.literal(root)) }
	id := root as ReferenceId
	mut store := &b.values
	if mut store is &ReceiverQuery { return store.read(id, b) }
	return b.output(id)?.value
}

fn (b &BodyBinder) symbol(id ReferenceId) ?SymbolId {
	target := b.target(id)?
	return if target is SymbolId { target } else { none }
}

fn (b &BodyBinder) target(id ReferenceId) ?ReferenceTarget {
	reference := b.body.reference(id)
	if reference.kind == .computed {
		mut slot := b.output(id)?
		formula := b.body.formula(id)?
		slot.value = b.compute(formula)
		return none
	}
	if reference.unqualified() { return b.unqualified(id, reference) }
	lookup := b.member(reference) or {
		return b.imported(id, reference)
	}
	selected := lookup.select(reference.name, false)
	if member := selected.member { return b.bind(id, member) }
	if selected.fit != .mismatch { return none }
	return lookup.missing(reference)
}

fn (b &BodyBinder) member(ref Reference) ?MemberLookup {
	if b.context == none { return none }
	receiver := b.member_receiver(ref)?
	return b.members(receiver, ref.kind)
}

fn (b &BodyBinder) member_receiver(ref Reference) ?MemberReceiver {
	if ref.kind.enum_shorthand() {
		typ := b.expected(ref.ReferenceUse)?
		return MemberReceiver(TypeReceiver{typ})
	}
	source := ref.operand(b.body)?.source
	if source is ValueOrigin { return b.projected(source) }
	if source !is hir.ArgumentSlot { return none }
	value := b.formal(source)?
	record := b.world.representation(value, .initializer)?
	return MemberReceiver(TypeReceiver{record})
}

fn (b &BodyBinder) expected(use hir.ReferenceUse) ?ValueType {
	value := b.expected_type(use.operand(b.body)?)?
	mut typ := b.world.representation(value, .value)?
	if typ.shape.head() != .nominal && use.kind != .pattern {
		typ = b.world.representation(typ.project(.unwrap)?, .value)?
	}
	if typ.shape.head() != .nominal { return none }
	return typ
}

fn (b &BodyBinder) expected_type(expected hir.ExpectedType) ?ValueType {
	source := expected.source
	mut typ := match source {
		hir.ResultSlot { b.result_type(source)? }
		ValueOrigin { b.instance(source)? }
		hir.ArgumentSlot { b.formal(source)? }
	}
	for _ in 0 .. expected.elements { typ = b.project_type(typ, .index)? }
	return typ
}

fn (b &BodyBinder) result_type(slot hir.ResultSlot) ?ValueType {
	owner := b.body.owner
	args := b.instance_args
	if slot.arity == 1 { return b.world.value_type(owner, args) }
	types := b.index.item(owner)?.typ[hir.ResultTypes]()?
	return b.world.declared_type(b.index, owner, types.at(slot)?, args)
}

fn (b &BodyBinder) formal(slot hir.ArgumentSlot) ?ValueType {
	callee := b.projected(slot.callee)?
	if callee !is Callable { return none }
	return callee.parameters(b.world)?.type_at(slot.index)
}

fn (b &BodyBinder) variant(id ReferenceId, owner ItemId,
	explicit ?&Substitution) ?MemberReceiver {
	index := b.world.scope(owner.file)?.index
	item := index.item(owner)?
	parent := Nominal{index.id(item.parent), .sum_type}
	mut result := ValueType{parent, hir.nominal_shape, explicit}
	if pattern := b.body.patterns.get(id) {
		subject := b.expected(pattern)?
		if subject.head != result.head { return none }
		if explicit != none && !subject.same(result) { return none }
		result = subject
	}
	if !item.modifiers.has(.payload) { return MemberReceiver(result) }
	call := Callable{ owner: owner, arguments: result.arguments }
	return MemberReceiver(VariantConstructor{call})
}

fn (b &BodyBinder) unqualified(id ReferenceId,
	reference Reference) ?ReferenceTarget {
	body := b.body
	names := body.names_at(id)
	first := names.visible(reference.name) or {
		return b.module_target(id, reference)
	}
	local := names.binding(first)?
	original := body.original(local)?
	target := b.local_symbol(original)?
	visible := if original == local { target } else { local.symbol(body.owner) }
	mut slot := b.output(id) or { return visible }
	if target.kind == .parameter {
		shape := body.annotation(id)
		args := b.instance_args
		typ := ValueType.parameter(target, shape, args) or { return visible }
		slot.value = MemberReceiver(TypeReceiver{typ})
		return visible
	}
	origin := body.types.get(original) or { return visible }
	projected := b.projected(origin) or { return visible }
	if projected is TypeReceiver || projected is CallResults { return visible }
	slot.value = projected
	return visible
}

fn (b &BodyBinder) local_symbol(original hir.LocalId) ?SymbolId {
	body := b.body
	symbol := original.symbol(body.owner)
	local := body.local(original)
	if local.kind in [.implicit, .contextual] { return none }
	if local.kind == .pattern {
		origin := body.types.get(original)?
		receiver := b.value(origin.root)?
		if receiver !is VariantConstructor { return none }
	}
	if local.kind != .type_parameter || local.scope != hir.root_scope {
		return symbol
	}
	context := b.context or { return symbol }
	return context.parameter(local.name) or { symbol }
}

fn (b &BodyBinder) projected(origin ValueOrigin) ?MemberReceiver {
	mut projected := b.value(origin.root)?
	if origin.plain() { return projected }
	uses := b.body.projections(origin)
	for use in uses {
		projected = b.project(projected, use)?
	}
	return projected
}

fn (b &BodyBinder) instance(source hir.ValueInput) ?ValueType {
	if source !is ValueOrigin { return none }
	value := b.projected(source)?
	if value is ValueType { return value }
	return none
}

fn (b &BodyBinder) locals(mut out SourceBinder) {
	body := b.body
	for site in body.local_sites.ordered {
		id := site.id
		selection := site.selection
		symbol := b.local_symbol(id) or { continue }
		reference := symbol.occurrence(body, .declaration) or { continue }
		out.sites << NameSite[SymbolReference]{reference, selection}
		if out.buffer.detail == .names { continue }
		origin := body.types.get(id) or { continue }
		typ := b.instance(origin) or { continue }
		local := TypedLocal{body.local(id).kind, typ}
		out.inferred << NameSite[TypedLocal]{local, selection}
	}
}

fn (b &BodyBinder) namespace(reference Reference) ?ModuleName {
	body := b.body
	id_root := reference.qualifier(body)?
	root := body.reference(id_root)
	if body.names_at(id_root).visible(root.name) != none { return none }
	return b.FileScope.namespace(root.name, b.context?)
}

fn (b &BodyBinder) imported(id ReferenceId, ref Reference) ?ReferenceTarget {
	module_name := b.namespace(ref)?
	found := module_name.member(b.world, ref.identifier())
	if found == missing_name && ref.name != '' {
		return MissingExport{module_name.name}
	}
	return b.declaration(id, found, ref.kind)
}

fn (b &BodyBinder) module_target(id ReferenceId,
	reference Reference) ?ReferenceTarget {
	if reference.kind == .capture { return none }
	context := b.context?
	name := reference.name
	if symbol := context.parameter(name) { return symbol }
	if name in ['', '_'] { return none }
	kind := reference.kind
	builtin := TypeClass.builtin(name) != none
	if builtin && kind in [.type_name, .signature_type, .callee] {
		mut slot := b.output(id)?
		typ := ValueType{ head: name, shape: b.body.annotation(id) }
		slot.value = b.type_receiver(id, typ)
		return none
	}
	found := b.FileScope.unqualified(name)
	if found is Definition && found.kind == .global {
		if b.qualifies_module(id) { return none }
	}
	if found != missing_name { return b.declaration(id, found, kind) }
	if builtin || kind == .signature_type { return none }
	if name[0].is_capital() && kind != .type_name { return none }
	if name in ['C', 'JS'] || context.receiver_parameter(name) { return none }
	return match kind {
		.type_name { MissingName.type_name }
		.callee { MissingName.function }
		else { MissingName.value }
	}
}

fn (b &BodyBinder) qualifies_module(root ReferenceId) bool {
	member := b.body.references[root.index + 1] or { return false }
	qualifier := member.qualifier(b.body) or { return false }
	if qualifier != root { return false }
	target := b.namespace(member) or { return false }
	return target.member(b.world, member.identifier()) != missing_name
}

fn (b &BodyBinder) declaration(id ReferenceId, found Resolution,
	kind hir.ReferenceKind) ?SymbolId {
	if found !is Definition { return none }
	definition := found as Definition
	if kind in [.type_name, .signature_type] && !definition.is_type() {
		return none
	}
	return b.bind(id, BoundDefinition{definition, none})
}

fn (b &BodyBinder) bind(id ReferenceId, target BoundDefinition) SymbolId {
	if mut slot := b.output(id) { slot.value = b.receiver(id, target) }
	return target.id
}

fn (b &BodyBinder) receiver(id ReferenceId, target BoundDefinition) ?MemberReceiver {
	owner := target.id.owner
	args := target.arguments
	if target.kind == .variant { return b.variant(id, owner, args) }
	if target.kind in [.function, .method] {
		return b.callable(id, target)
	}
	head := Nominal.from(target.Definition) or {
		return MemberReceiver(b.world.value_type(owner, args)?)
	}
	typ := ValueType{head, b.body.annotation(id), args}
	return b.type_receiver(id, typ)
}

fn (b &BodyBinder) type_receiver(id ReferenceId,
	typ ValueType) ?MemberReceiver {
	if b.body.reference(id).kind == .callee {
		actual := b.body.actuals.get(id)?
		if actual.range.end - actual.range.start != 1 { return none }
		arg := b.body.arguments(actual.range)[0]
		contextual := arg is hir.InputKind && arg == .contextual
		if contextual && typ.head is string { return none }
	}
	actual := b.body.applications.get(id) or {
		return MemberReceiver(TypeReceiver{typ})
	}
	env := b.type_environment(id)?
	applied := env.apply(typ, env.arguments(actual))?
	return MemberReceiver(TypeReceiver{applied})
}

fn (b &BodyBinder) type_environment(id ReferenceId) ?TypeEnvironment {
	return TypeEnvironment{
		world:        b.world
		context:      b.context?
		site:         ReferenceCursor{b.body, id}
		substitution: b.instance_args
	}
}
