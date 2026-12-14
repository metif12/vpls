module hir

import modules.ast { NamePath, NominalHead, Selector }
import modules.syntax { Element, Kind, Walk }

pub enum ValueUse as u8 {
	identity
	invalid
	payload
	construct
	typed
	function
	call
	application
	specialize
	address
	dereference
	index
	slice
	option
	result
	unwrap
	optional_fallback
	checked_index
	iteration
}

fn ValueUse.from(node Element) ?ValueUse {
	match node.kind {
		.bracket_application { return ValueUse.application }
		.index_expression { return ValueUse.index }
		.slice_expression { return ValueUse.slice }
		.prefix_expression, .postfix_expression {}
		else { return none }
	}
	mut children := node.children()
	use := match children.token()?.token {
		.ampersand { ValueUse.address }
		.star { ValueUse.dereference }
		.question { ValueUse.option }
		.bang { ValueUse.result }
		else { return none }
	}
	prefix := use in [.address, .dereference]
	if prefix != (node.kind == .prefix_expression) { return none }
	return use
}

fn (use ValueUse) indexed(arguments Walk) ?ValueUse {
	if use == .slice { return use }
	mut children := arguments
	argument := children.node()?
	single := children.node() == none
	indexable := single && ast.TypeRef.cast(argument) == none
	if indexable { return use }
	return if use == .application { ValueUse.specialize } else { none }
}

pub struct Never {}

pub type ValueRoot = Literal | ReferenceId | Never

@[noinit]
pub struct ValueOrigin {
	start int
	end   int
pub:
	root ValueRoot @[required]
}

pub fn (o ValueOrigin) plain() bool {
	return o.start == o.end
}

pub fn (o ValueOrigin) reference() ?ReferenceId {
	root := o.root
	if root is ReferenceId { return root }
	return none
}

fn (o ValueOrigin) direct_reference() ?ReferenceId {
	if !o.plain() { return none }
	return o.reference()
}

fn (callee ValueOrigin) call_target(state &BodyLowering) ?ReferenceId {
	id := callee.reference()?
	if state.references[id.index].kind != .callee { return none }
	if callee.plain() { return id }
	if callee.end - callee.start != 1 { return none }
	use := state.projections[callee.start]
	return if use in [.specialize, .application] { id } else { none }
}

pub struct ArgumentSlot {
pub:
	callee ValueOrigin
	index  int
}

pub type TypeSource = ArgumentSlot | ResultSlot | ValueOrigin

fn (want TypeSource) input() ?ValueOrigin {
	return match want {
		ValueOrigin { want }
		ArgumentSlot { want.callee }
		ResultSlot { none }
	}
}

pub struct Expected[T] {
pub:
	source   T
	elements int
}

pub type ExpectedType = Expected[TypeSource]

fn (hint ExpectedType) in_scope(scope ScopeId,
	mut body BodyLowering) ?ExpectedType {
	source := hint.source
	if source !is ResultSlot { return hint }
	return ExpectedType{body.result_type(source, scope)?, hint.elements}
}

type EnumSource = CallSlot | TypeSource

type EnumContext = Expected[EnumSource]

fn (hint EnumContext) nested(layers int) EnumContext {
	return EnumContext{hint.source, hint.elements + layers}
}

fn (hint EnumContext) member(token Element, scope ScopeId,
	mut lowering BodyLowering) ValueInput {
	source := hint.source
	if source is CallSlot {
		member := ArgumentMember{source.index, hint.elements, scope, token}
		lowering.calls[source.call].members << member
		return InputKind.contextual
	}
	expected := ExpectedType{source as TypeSource, hint.elements}
	use := lowering.member(.implicit_member, expected)
	return ValueOrigin{ root: lowering.path_part(token, scope, use) }
}

pub struct TypeCheck {
pub:
	range    Span
	expected ExpectedType
	actual   ValueOrigin
}

pub enum InputKind as u8 {
	unknown
	spread
	contextual
}

pub type ValueInput = ValueOrigin | InputKind

pub enum Literal as u8 {
	integer
	floating
	boolean
	text
	rune_value
	c_string
}

fn Literal.from(node Element) ?Literal {
	mut value := node
	mut signed := false
	for value.kind in [.group_expression, .prefix_expression] {
		mut parts := value.children()
		prefix := value.kind == .prefix_expression
		if prefix && parts.token()?.token !in [.plus, .minus] { return none }
		signed = signed || prefix
		value = parts.only_node()?
	}
	if value.kind !in [.literal, .string_expression] { return none }
	word := value.children().first_token()?
	if signed && word.token != .number { return none }
	if value.kind == .string_expression {
		return if word.end - word.start == 1 { Literal.text } else { none }
	}
	spelling := word.borrowed_text()
	if word.token == .character {
		return if spelling[0] == `c` { Literal.c_string } else { .rune_value }
	}
	match word.token {
		.kw_true, .kw_false { return Literal.boolean }
		.raw_string { return Literal.text }
		.number {}
		else { return none }
	}
	prefix := spelling.len > 1 && spelling[0] == `0`
	radix := prefix && spelling[1] in [`b`, `B`, `o`, `O`, `x`, `X`]
	if radix { return Literal.integer }
	fraction := spelling.contains_any('.eE')
	return if fraction { Literal.floating } else { Literal.integer }
}

pub fn (literal Literal) builtin() TypeName {
	name := match literal {
		.integer { 'int' }
		.floating { 'f64' }
		.boolean { 'bool' }
		.text { 'string' }
		.rune_value { 'rune' }
		.c_string { 'u8' }
	}
	if literal == .c_string {
		return TypeName{ name: name, shape: reference_shape }
	}
	return TypeName{ name: name }
}

pub enum Operator as u8 {
	add
	arithmetic
	integral
	choice
}

pub type Operation = TypeLayer | Operator | ResultSlot

pub struct Formula {
pub:
	op    Operation
	range Span
}

@[params]
struct ValueRequest {
	sink ?ValueTarget
	role ReferenceKind
	use  ValueUse
}

struct Operand {
	node   Element
	role   ReferenceKind
	needed bool = true
}

fn Operand.handles(kind syntax.Kind) bool {
	return match kind {
		.name, .group_expression, .member_expression { true }
		.prefix_expression, .postfix_expression, .or_expression { true }
		.call_expression, .bracket_application, .index_expression { true }
		.array_initializer, .array_literal, .fixed_array_literal { true }
		.map_expression, .struct_expression, .slice_expression { true }
		.function_expression { true }
		else { false }
	}
}

struct MemberStep {
	site Element
	role ReferenceKind
}

struct Specialization {
	arguments Walk
	use       ValueUse
}

type ValueTarget = ExpectedValue
	| &BranchResult
	| Walk
	| BindingSlot
	| ResultBindings

type ValueStep = ScopeId
	| Operand
	| MemberStep
	| Specialization
	| Operands
	| Element
	| InputSlot
	| Formula
	| ValueUse

struct InputSlot {
	index int
	hint  ?EnumContext
}

type BindingSlot = int

struct ResultBindings {
	slots Span
	check ?Span
}

fn (r ResultBindings) bind(value ValueInput, scope ScopeId,
	mut lowering BodyLowering) {
	defer {
		if r.check != none { lowering.binding_values.trim(r.slots.start) }
	}
	if value !is ValueOrigin { return }
	check := lowering.check_types || lowering.guards.len > 0
	if r.check != none && !check { return }
	first := lowering.evidence.len
	lowering.evidence << value
	input := Span{first, first + 1}
	arity := r.slots.end - r.slots.start
	for i in 0 .. arity {
		if lowering.control.checkpoint(i) { return }
		formula := Formula{ResultSlot{i, arity}, input}
		range := r.check or {
			lowering.binding_values << lowering.formula(formula, scope)
			continue
		}
		target := lowering.binding_values[r.slots.start + i]
		if target !is ValueOrigin { continue }
		want := target as ValueOrigin
		actual := lowering.formula(formula, scope)
		lowering.required.include(want.root)
		expected := ExpectedType{ source: want }
		lowering.check(ExpectedValue{range, expected}, actual)
	}
}

struct ExpectedValue {
	range    Span
	expected ExpectedType
}

struct ValueRun {
	base   int
	scope  ScopeId
	target ?ValueTarget
}

const contextual_values = [
	Kind.match_expression,
	.if_expression,
	.group_expression,
	.array_literal,
	.fixed_array_literal,
	.map_expression,
]!

fn (mut l BodyLowering) value(node Element, scope ScopeId,
	request ValueRequest) {
	run := ValueRun{l.value_steps.len, scope, request.sink}
	if request.use != .identity { l.value_steps << request.use }
	input := Operand{node, request.role, request.sink != none}
	origin := l.operand(input, run)
	l.resume(run, origin)
}

fn (mut l BodyLowering) resume(run ValueRun, value ValueInput) {
	mut active := run
	mut origin := value
	for turn := 0; l.value_steps.len > run.base; turn++ {
		if l.control.checkpoint(turn) { return }
		step := l.value_steps.pop()
		if step is ScopeId {
			active = ValueRun{ ...active, scope: step }
			continue
		}
		if step is Element {
			l.start_choice(step, active, origin)
			return
		}
		origin = l.evaluate(step, active, origin)
	}
	if target := run.target { l.deliver(target, active.scope, origin) }
}

fn (mut l BodyLowering) evaluate(step ValueStep, run &ValueRun,
	value ValueInput) ValueInput {
	scope := run.scope
	if step is Operand { return l.operand(step, run) }
	if step is Formula {
		seed := l.evidence[step.range.start]
		if seed is InputKind && seed == .contextual { return seed }
		return l.formula(step, scope)
	}
	if step is Operands {
		step.finish(run, value, mut l)
		return InputKind.unknown
	}
	if step is InputSlot {
		l.evidence[step.index] = value
		return InputKind.unknown
	}
	if step is ValueUse && step == .call {
		inputs := l.calls.pop()
		if value is ValueOrigin { inputs.bind(value, mut l) }
	}
	if value !is ValueOrigin { return InputKind.unknown }
	origin := value as ValueOrigin
	if step is MemberStep {
		use := l.member(step.role, source: origin)
		id := l.path_part(step.site, scope, use)
		return ValueOrigin{ root: id }
	}
	if step is Specialization {
		if id := origin.direct_reference() { l.specialize(id, step.arguments) }
		return l.project(origin, step.use)
	}
	return l.project(origin, step as ValueUse)
}

fn (mut l BodyLowering) deliver(target ValueTarget, scope ScopeId,
	value ValueInput) {
	mut sink := target
	match mut sink {
		&BranchResult { sink.record(value, l) }
		Walk {
			patterns := l.patterns(value, none)
			l.frames << BodyFrame{patterns, scope, sink}
		}
		BindingSlot { l.binding_values[int(sink)] = value }
		ResultBindings { sink.bind(value, scope, mut l) }
		ExpectedValue { l.check(sink, value) }
	}
}

fn (mut l BodyLowering) operand(input Operand, run &ValueRun) ValueInput {
	scope := run.scope
	unknown := InputKind.unknown
	mut current := input
	for step := 1; current.node.kind != .name; step++ {
		if l.control.checkpoint(step) { return unknown }
		member := Selector.cast(current.node) or {
			current = l.projection(current, scope) or { break }
			continue
		}
		parent := member.receiver or {
			hint := l.enum_context(run, 0) or { return unknown }
			return hint.member(member.site, scope, mut l)
		}
		if parent.kind != .name {
			l.value_steps << MemberStep{member.site, current.role}
			current = Operand{ node: parent }
			continue
		}
		name := NamePath.cast(parent) or { return unknown }
		root := l.path_part(name.root, scope, ReferenceUse{})
		use := l.direct_member(root, current.role, .path)
		id := l.path_part(member.site, scope, use)
		return ValueOrigin{ root: id }
	}
	node := current.node
	role := current.role
	if origin := l.atom(node, scope, role) { return origin }
	if call := ast.Invocation.cast(node) {
		l.invocation(call, scope)
		return unknown
	}
	if l.expression(current, scope) { return unknown }
	if node.kind == .function_expression {
		return l.closure(node, scope) or { return unknown }
	}
	if node.kind == .struct_expression {
		return l.construction(node, scope) or { return unknown }
	}
	if node.kind in [.array_initializer, .map_expression] {
		return l.container(node, scope) or { return unknown }
	}
	if node.kind == .postfix_expression {
		l.children(node, scope, .write)
		return unknown
	}
	if Operand.handles(node.kind) {
		l.children(node, scope, role)
	} else {
		l.frames << BodyFrame.region(node, scope)
	}
	return unknown
}

fn (mut l BodyLowering) expression(input Operand, scope ScopeId) bool {
	node := input.node
	if node.kind == .if_expression {
		if !input.needed { return false }
		l.value_steps << node
		return true
	}
	if node.kind == .match_expression {
		if !input.needed { return false }
		inputs := ast.MatchInputs.cast(node) or { return false }
		l.value_steps << inputs.pattern
		l.value_steps << Operand{ node: inputs.subject }
		return true
	}
	mut inputs := Operands.from(input) or { return false }
	first := inputs.items.node() or { return true }
	value := l.element_value(first, scope)
	l.value_steps << inputs
	l.value_steps << Operand{ node: value }
	return true
}

fn (mut l BodyLowering) atom(node Element, scope ScopeId,
	role ReferenceKind) ?ValueOrigin {
	if node.kind in [.name, .named_type, .qualified_type] {
		path := NamePath.cast(node)?
		return ValueOrigin{ root: l.path(path, scope, role) }
	}
	literal := Literal.from(node)?
	if node.kind != .literal { l.children(node, scope, .value) }
	return ValueOrigin{ root: literal }
}

fn (mut l BodyLowering) projection(input Operand, scope ScopeId) ?Operand {
	node := input.node
	if node.kind in [.group_expression, .expression_list] {
		return Operand{ ...input, node: node.children().only_node()? }
	}
	if node.kind == .or_expression { return l.handler(node, scope) }
	mut use := ValueUse.from(node)?
	child, children := node.split_node()?
	if use in [.index, .application, .slice] {
		use = use.indexed(children)?
		l.frames << BodyFrame{ scope: scope, walk: children }
	}
	if use in [.application, .specialize] {
		l.value_steps << Specialization{children, use}
		role := input.role
		return Operand{ node: child, role: role }
	}
	l.value_steps << use
	return Operand{ node: child }
}

fn (mut l BodyLowering) project(origin ValueOrigin,
	use ValueUse) ValueOrigin {
	if use == .identity { return origin }
	last := origin.end - 1
	previous := l.projections[last] or { ValueUse.invalid }
	if previous == .checked_index && use == .option { return origin }
	indexed := !origin.plain() && previous in [.index, .application]
	indexed_use := match use {
		.option { ValueUse.invalid }
		.result, .unwrap { ValueUse.checked_index }
		else { use }
	}
	if indexed && indexed_use != use {
		l.projections[last] = indexed_use
		return origin
	}
	start := if origin.plain() { l.projections.len } else { origin.start }
	l.projections << use
	return ValueOrigin{start, l.projections.len, origin.root}
}

fn (l &BodyLowering) write_target(hint ExpectedType) ?ReferenceId {
	if l.guards.len == 0 || hint.elements > 0 { return none }
	source := hint.source
	if source !is ValueOrigin { return none }
	origin := source as ValueOrigin
	id := origin.direct_reference()?
	return if l.references[id.index].kind == .write { id } else { none }
}

fn (mut l BodyLowering) check(sink ExpectedValue, value ValueInput) {
	if value !is ValueOrigin { return }
	actual := value as ValueOrigin
	if l.check_types {
		l.checks << TypeCheck{sink.range, sink.expected, actual}
	}
	if id := l.write_target(sink.expected) {
		end := sink.range.end
		proof := &Refinement{ value: actual }
		l.writes[id.index] = AssignmentValue{end, proof}
	} else if !l.check_types {
		return
	}
	l.required.include(actual.root)
}

fn (mut l BodyLowering) expected_value(node Element, scope ScopeId,
	hint ExpectedType) {
	token := Selector.implicit(node)
	plain := token == none && node.kind !in contextual_values
	if plain && !l.check_types && l.write_target(hint) == none {
		l.visit(node, scope, .value)
		return
	}
	expected := hint.in_scope(scope, mut l) or {
		l.visit(node, scope, .value)
		return
	}
	if token != none {
		use := l.member(.implicit_member, expected)
		l.path_part(token, scope, use)
		return
	}
	if input := expected.source.input() { l.required.include(input.root) }
	range := Span.trimmed(node)
	l.value(node, scope, sink: ExpectedValue{range, expected})
}

fn (l &BodyLowering) same_witness(lhs ValueInput, rhs ValueInput) bool {
	if lhs !is ValueOrigin { return false }
	if rhs !is ValueOrigin { return false }
	if !lhs.plain() || !rhs.plain() { return false }
	left, right := lhs.root, rhs.root
	if left is Literal { return right is Literal && left == right }
	if left !is ReferenceId || right !is ReferenceId { return false }
	ref := l.references[left.index]
	if ref.kind != .implicit_member { return false }
	other := l.references[right.index]
	return ref.ReferenceUse == other.ReferenceUse && ref.name == other.name
}

fn (mut l BodyLowering) enum_context(run &ValueRun, depth int) ?EnumContext {
	mut layers := depth
	for i := l.value_steps.len - 1; i >= run.base; i-- {
		step := l.value_steps[i]
		if step is InputSlot { return step.hint?.nested(layers) }
		if step !is Operands { return none }
		if step.op is Operator { return none }
		layers++
	}
	mut target := run.target?
	if mut target is &BranchResult {
		return target.context(mut l)?.nested(layers)
	}
	if target !is ExpectedValue { return none }
	expected := target.expected
	return EnumContext{expected.source, expected.elements + layers}
}

fn (mut l BodyLowering) formula(step Formula, scope ScopeId) ValueOrigin {
	id := ReferenceId{l.references.len}
	slot := l.operations.len
	reference := Reference{ scope: scope, kind: .computed, slot: slot }
	l.references << reference
	l.actuals.append(id, InputRange{scope, step.range})
	l.operations << step.op
	return ValueOrigin{ root: id }
}

fn (mut l BodyLowering) construction(node Element,
	scope ScopeId) ?ValueOrigin {
	name, walk := node.split_node()?
	head := NominalHead.cast(name) or {
		l.frames << BodyFrame{ scope: scope, walk: walk }
		typ := BodyFrame{
			scope:  scope
			action: ReferenceKind.type_name
			walk:   Walk.single(name)
		}
		l.frames << typ
		return none
	}
	receiver := l.nominal(head, scope)
	origin := ValueOrigin{ root: receiver }
	if fields := node.lookup(.construction_body) {
		use := l.member(.field, source: origin)
		l.frames << BodyFrame{use, scope, fields.children()}
	}
	return l.project(origin, .construct)
}

fn (mut l BodyLowering) field(node Element, scope ScopeId, owner ReferenceUse) {
	binding := ast.KeyValue.read(node, .field_initializer) or {
		l.frames << BodyFrame.region(node, scope)
		return
	}
	id := l.path_part(binding.key, scope, owner)
	origin := ValueOrigin{ root: id }
	l.expected_value(binding.value, scope, source: origin)
}
