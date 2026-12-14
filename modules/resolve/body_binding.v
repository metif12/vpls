module resolve

import modules.hir {
	TypeClass,
	Body,
	NameSite,
	Reference,
	ReferenceId,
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

const bool_type = ValueType.literal(.boolean)
const int_type = ValueType.literal(.integer)

pub fn (w &World) argument_scope(body &Body) ?&Body {
	file := w.scope(body.owner.file)?
	context := TypeContext.from(file.index, body.owner)
	binder := BodyBinder{file, body, context, &ReceiverQuery{}, none, []}
	return binder.scoped().body
}

struct BodyBinder {
	FileScope
	body          &Body
	context       ?TypeContext
	values        ReceiverStore
	instance_args ?&Substitution
mut:
	elements []?ValueType
}

fn (b BodyBinder) scoped() BodyBinder {
	count := b.body.shorthand.len
	if count == 0 { return b }
	mut resolver := b
	if b.values is ReceiverSlots {
		resolver = BodyBinder{ ...b, values: &ReceiverQuery{} }
	}
	resolver.elements = []?ValueType{len: count, init: none}
	body := b.body.bind_arguments(mut resolver)
	return BodyBinder{ ...resolver, body: body, values: b.values }
}

fn (mut b BodyBinder) classify(body &Body, slot int) hir.ArgumentBinding {
	call := body.shorthand[slot]
	ref := body.reference(call)
	binder := BodyBinder{ ...b, body: body }
	if binder.namespace(ref) != none { return .ordinary }
	value := binder.member_receiver(ref) or { return .unknown }
	if value !is ValueType { return .ordinary }
	world := b.world
	base := world.representation(value, .receiver) or { return .unknown }
	layer := base.shape.head()
	if layer in [.array, .fixed_array] {
		if binder.array_override(value, ref) { return .ordinary }
		b.elements[slot] = base.project(.index)
		return .array
	}
	if layer != .nominal { return .ordinary }
	if base.head is SymbolId { return .unknown }
	head := base.nominal() or { return .ordinary }
	builtin := world.imported(b.module, 'builtin', 'array')
	if builtin is Definition && builtin.id.owner == head.owner {
		return .array
	}
	return .ordinary
}

fn (b &BodyBinder) array_override(value ValueType, ref Reference) bool {
	alias := value.nominal() or { return false }
	if alias.kind != .alias { return false }
	members := b.members(value, .callee) or { return false }
	method := members.select(ref.identifier(), .resolve).member or {
		return false
	}
	return !b.from_builtin(method.id.owner)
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
	receiver := b.member_receiver(reference) or {
		return b.imported(id, reference)
	}
	lookup := b.members(receiver, reference.kind)
	mut selected := MemberSelection{}
	if members := lookup {
		selected = members.select(reference.name, .resolve)
	}
	if call := b.collection_call(id, receiver, selected) {
		if mut slot := b.output(id) { slot.value = call }
		return selected.member?.id
	}
	if member := selected.member { return b.bind(id, member) }
	if selected.fit != .mismatch { return none }
	members := lookup or { return b.imported(id, reference) }
	return members.missing(reference)
}

fn (b &BodyBinder) collection_call(id ReferenceId, receiver MemberReceiver,
	selected MemberSelection) ?TypedCall {
	if receiver !is ValueType { return none }
	ref := b.body.reference(id)
	if ref.kind != .callee { return none }
	base := b.world.representation(receiver, .receiver)?
	layer := base.shape.head()
	if layer !in [.array, .fixed_array, .map] { return none }
	mut decl := ?Callable(none)
	if member := selected.member {
		if !b.from_builtin(member.id.owner) { return none }
		decl = Callable{ owner: member.id.owner }
	} else if selected.fit != .mismatch {
		return none
	}
	name := ref.identifier()
	if layer == .map { return base.map_call(name, decl) }
	if name in ['first', 'last', 'pop', 'pop_left'] {
		return TypedCall{base.project(.index), decl, .empty}
	}
	if name in ['clone', 'reverse', 'filter'] {
		kind := if name == 'filter' { CallInput.predicate } else { .empty }
		return TypedCall{base.project(.slice), decl, kind}
	}
	return match name {
		'map' { TypedCall{b.mapped_type(id, base), decl, .value} }
		'sort' { TypedCall{none, decl, .comparison} }
		'sorted' { TypedCall{base, decl, .comparison} }
		'sorted_with_compare' { TypedCall{base, decl, .value} }
		'repeat' { TypedCall{base, decl, .integer} }
		'any', 'all' { TypedCall{bool_type, decl, .predicate} }
		'count' { TypedCall{int_type, decl, .predicate} }
		else { none }
	}
}

fn (b &BodyBinder) mapped_type(id ReferenceId, base ValueType) ?ValueType {
	inputs := b.body.actuals.get(id)?
	args := b.body.arguments(inputs.range)
	if args.len != 1 { return none }
	source := args[0]
	if source !is hir.ValueOrigin { return none }
	mut item := b.projected(source)?
	if item is Callable || item is TypedCall {
		item = b.project(item, .call)?
	}
	if item !is ValueType { return none }
	shape := base.shape.map_elements(item.shape)
	return ValueType{ ...item, shape: shape }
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
	env := b.world.type_scope(owner, args, .instance)?
	types := env.context.item().typ[hir.ResultTypes]()?
	return env.instantiate(types.at(slot)?)
}

fn (b &BodyBinder) parameters(id ReferenceId) ?Parameters {
	b.body.actuals.get(id)?
	return b.value(id)?.callable()?.parameters(b.world)
}

fn (b &BodyBinder) formal(slot hir.ArgumentSlot) ?ValueType {
	callee := b.projected(slot.callee)?
	if callee is TypedCall {
		if slot.index != 0 { return none }
		if callee.input == .integer { return int_type }
		if callee.input !in [.predicate, .comparison] { return none }
		return bool_type
	}
	if callee !is Callable { return none }
	params := callee.parameters(b.world)?
	item := params.context.item()
	builtin_copy := 'copy' in item.names && item.method == none
	if builtin_copy && b.from_builtin(callee.owner) {
		return b.copy_parameter(slot, params)
	}
	return params.type_at(slot.index)
}

fn (b &BodyBinder) copy_parameter(slot hir.ArgumentSlot,
	params Parameters) ?ValueType {
	id := slot.callee.reference()?
	inputs := b.body.actuals.get(id)?
	args := b.body.arguments(inputs.range)
	if args.len != 2 { return none }
	dst := b.world.representation(b.instance(args[0])?, .receiver)?
	array := dst.project(.slice) or { return params.type_at(slot.index) }
	if slot.index == 0 { return dst }
	src := b.world.representation(b.instance(args[1])?, .receiver)?
	if src.value_class() != .text { return array }
	element := b.world.representation(array.project(.index)?, .value)?
	if element.shape.head() != .nominal { return array }
	return if element.head == TypeHead('u8') { src } else { array }
}

fn (b &BodyBinder) variant(id ReferenceId, owner hir.ItemId,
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
	binding := body.local(original)
	if site := body.argument_site(binding) {
		if site.binding != .array { return none }
		mut slot := b.output(id)?
		element := b.elements[site.slot]
		slot.value = MemberReceiver(element?)
		return none
	}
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
	slot.value = match projected {
		TypeReceiver, CallResults { return visible }
		ValueType { MemberReceiver(b.refined(reference, projected)) }
		else { projected }
	}
	return visible
}

fn (b &BodyBinder) refined(ref Reference, value ValueType) ValueType {
	proof := ref.refinement or { return value }
	if id := proof.call {
		source := b.value(id) or { return value }
		call := source.callable() or { return value }
		if !call.diverges { return value }
	}
	if origin := proof.value {
		actual := b.instance(origin) or { return value }
		if actual.shape.head() == .optional { return value }
	}
	return b.project_type(value, .option) or { value }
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
	for use in uses { projected = b.project(projected, use)? }
	return projected
}

fn (b &BodyBinder) compute(formula hir.Formula) ?MemberReceiver {
	inputs := b.body.arguments(formula.range)
	op := formula.op
	if op is hir.ResultSlot {
		source := inputs[0]
		if source !is hir.ValueOrigin { return none }
		results := b.projected(source)?
		if results !is CallResults { return none }
		tuple := results as CallResults
		if tuple.layer != .nominal { return none }
		hint := tuple.types.at(op)?
		return MemberReceiver(tuple.env.instantiate(hint)?)
	}
	choice := op is hir.Operator && op == .choice
	mut head := ?MemberReceiver(none)
	mut complete := true
	for slot, input in inputs {
		if b.world.control.checkpoint(slot) { return none }
		if input !is hir.ValueOrigin { return none }
		projected := b.projected(input)
		complete = complete && projected != none
		value := projected or { continue }
		if value is hir.Never && choice { continue }
		if value !is ValueType && value !is CallResults { return none }
		if head != none && !head.agrees(value) { return none }
		if head == none { head = value }
	}
	if !complete { return none }
	if choice { return head or { MemberReceiver(hir.Never{}) } }
	value := head?
	if value !is ValueType { return none }
	return MemberReceiver(value.operation(op, inputs.len)?)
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
		return CallInference.resolve(b, id, target)
	}
	head := Nominal.from(target.Definition) or {
		value := b.world.value_type(owner, args)?
		return b.refined(b.body.reference(id), value)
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
