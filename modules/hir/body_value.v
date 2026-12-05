module hir

import modules.ast { Children, NamePath, NominalHead, Selector }
import modules.syntax { Element, Walk }

pub enum ValueUse as u8 {
	identity
	invalid
	payload
	construct
	typed
	call
	application
	specialize
	address
	dereference
	index
	option
	result
	unwrap
	checked_index
	iteration
}

fn ValueUse.from(node Element) ?ValueUse {
	match node.kind {
		.bracket_application { return ValueUse.application }
		.index_expression { return ValueUse.index }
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
	if prefix != (node.kind == .prefix_expression) {
		return none
	}
	return use
}

fn (use ValueUse) indexed(arguments Walk) ?ValueUse {
	mut children := arguments
	argument := children.node()?
	single := children.node() == none
	indexable := single && ast.TypeRef.cast(argument) == none
	if indexable {
		return use
	}
	return if use == .application { ValueUse.specialize } else { none }
}

pub enum Literal as u8 {
	integer
	floating
	boolean
	text
	rune_value
	c_string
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

fn (mut l BodyLowering) project(origin ValueOrigin,
	use ValueUse) ValueOrigin {
	if use == .identity { return origin }
	last := origin.end - 1
	previous := l.projections[last] or { ValueUse.invalid }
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

pub struct FunctionResult {}

pub struct ArgumentSlot {
pub:
	callee ValueOrigin
	index  int
}

pub type TypeSource = ArgumentSlot | FunctionResult | ValueOrigin

fn (want TypeSource) input() ?ValueOrigin {
	return match want {
		ValueOrigin { want }
		ArgumentSlot { want.callee }
		FunctionResult { none }
	}
}

pub struct TypeCheck {
pub:
	range    Span
	expected TypeSource
	actual   ValueOrigin
}

fn (mut l BodyLowering) expected_value(node Element, scope ScopeId,
	source TypeSource) {
	token := Selector.implicit(node)
	targeted := node.kind in [.match_expression, .group_expression]
	if !l.check_types && !targeted && token == none {
		l.value(node, scope)
		return
	}
	mut expected := source
	if source is FunctionResult {
		expected = l.return_type(scope) or {
			l.value(node, scope)
			return
		}
	}
	if token != none {
		use := l.member(.implicit_member, expected)
		l.path_part(token, scope, use)
		return
	}
	if expected is ValueOrigin { l.required.include(expected.root) }
	range := Span{node.start, node.trimmed_end()}
	l.value(node, scope, sink: ExpectedValue{range, expected})
}

pub enum InputKind as u8 {
	unknown
	spread
	contextual
}

pub type ValueInput = ValueOrigin | InputKind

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
	mut parts := value.children()
	word := parts.token()?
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

pub enum Operation as u8 {
	call
	array
	add
	arithmetic
	integral
	mapping
	choice
}

fn Operation.from(node Element) ?Operation {
	if node.kind == .array_literal { return Operation.array }
	if node.kind == .map_expression && node.lookup(.map_type) == none {
		return Operation.mapping
	}
	if node.kind != .binary_expression { return none }
	mut parts := node.children()
	return match parts.token()?.token {
		.plus { Operation.add }
		.minus, .star, .slash { Operation.arithmetic }
		.percent, .pipe, .caret, .ampersand { Operation.integral }
		else { none }
	}
}

pub struct Formula {
	scope ScopeId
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

struct MemberStep {
	site Element
	role ReferenceKind
}

struct Specialization {
	arguments Walk
	use       ValueUse
}

type ValueTarget = ExpectedValue | &MatchResult | Walk | PendingSlot

type ValueStep = ScopeId
	| Operand
	| MemberStep
	| Specialization
	| &CallInputs
	| Walk
	| InputSlot
	| Formula
	| ValueUse

struct PendingSlot {
	index int
}

struct ExpectedValue {
	range    Span
	expected TypeSource
}

struct ValueRun {
	base   int
	scope  ScopeId
	target ?ValueTarget
}

fn (mut l BodyLowering) value(node Element, scope ScopeId,
	request ValueRequest) {
	run := ValueRun{l.value_steps.len, scope, request.sink}
	if request.use != .identity { l.value_steps << request.use }
	input := Operand{node, request.role, request.sink != none}
	origin := input.lower(scope, mut l)
	l.resume(run, origin)
}

fn (mut l BodyLowering) resume(run ValueRun, value ValueInput) {
	mut scope := run.scope
	mut origin := value
	for turn := 0; l.value_steps.len > run.base; turn++ {
		if l.control.checkpoint(turn) { return }
		step := l.value_steps.pop()
		if step is ScopeId {
			scope = step
			continue
		}
		if step is Walk {
			active := ValueRun{ ...run, scope: scope }
			l.start_match(step, active, origin)
			return
		}
		origin = l.evaluate(step, scope, origin)
	}
	if target := run.target { l.deliver(target, scope, origin) }
}

fn (mut l BodyLowering) computed(formula Formula) ValueOrigin {
	id := ReferenceId{l.references.len}
	l.references << Reference{ scope: formula.scope, kind: .computed }
	l.actuals.append(id, formula)
	return ValueOrigin{ root: id }
}

fn (mut l BodyLowering) evaluate(step ValueStep, scope ScopeId,
	value ValueInput) ValueInput {
	if step is Operand { return step.lower(scope, mut l) }
	if step is Formula { return l.computed(step) }
	if step is InputSlot {
		l.evidence[step.index] = value
		return InputKind.unknown
	}
	if value !is ValueOrigin { return InputKind.unknown }
	origin := value as ValueOrigin
	if step is MemberStep {
		use := l.member(step.role, origin)
		id := l.path_part(step.site, scope, use)
		return ValueOrigin{ root: id }
	}
	if step is &CallInputs {
		step.bind(origin, mut l)
		return l.project(origin, .call)
	}
	if step is Specialization {
		if id := origin.direct_reference() { l.specialize(id, step.arguments) }
		return l.project(origin, step.use)
	}
	return l.project(origin, step as ValueUse)
}

fn (mut l BodyLowering) deliver(target ValueTarget, scope ScopeId,
	value ValueInput) {
	match target {
		&MatchResult { l.pending << value }
		Walk {
			patterns := l.patterns(value, none)
			l.frames << BodyFrame{patterns, scope, target}
		}
		PendingSlot { l.pending[target.index] = value }
		ExpectedValue {
			if !l.check_types || value !is ValueOrigin { return }
			actual := value as ValueOrigin
			l.required.include(actual.root)
			check := TypeCheck{target.range, target.expected, actual}
			l.checks << check
		}
	}
}

fn (mut l BodyLowering) projection(input Operand, scope ScopeId) ?Operand {
	node := input.node
	if member := Selector.cast(node) {
		child := member.receiver?
		l.value_steps << MemberStep{member.site, input.role}
		return Operand{ node: child }
	}
	if node.kind in [.group_expression, .expression_list] {
		return Operand{ ...input, node: node.children().only_node()? }
	}
	if node.kind == .or_expression {
		child := l.handler(node, scope)?
		l.value_steps << ValueUse.unwrap
		return Operand{ node: child }
	}
	mut use := ValueUse.from(node)?
	mut children := node.children()
	child := children.node()?
	if use in [.index, .application] {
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

fn (mut l BodyLowering) expression(node Element, scope ScopeId) bool {
	if node.kind == .match_expression {
		inputs := ast.MatchInputs.cast(node) or { return false }
		l.value_steps << inputs.patterns
		l.value_steps << Operand{ node: inputs.subject }
		return true
	}
	op := Operation.from(node) or { return false }
	mut root := node
	if op == .mapping { root = node.lookup(.construction_body) or { node } }
	at := l.value_steps.len
	first := l.evidence.len
	l.value_steps << Formula{ scope: scope }
	for child in root.children() {
		if child.kind == .token { continue }
		slot := InputSlot{ index: l.evidence.len }
		source := if child.kind == .map_entry {
			l.map_value(child, scope, slot)
		} else {
			l.argument_source(child, scope, slot)
		}
		l.evidence << source
	}

	l.value_steps[at] = Formula{scope, op, Span{first, l.evidence.len}}
	return true
}

fn (mut l BodyLowering) map_value(entry Element, scope ScopeId,
	slot InputSlot) ValueInput {
	mut parts := entry.children()
	key := parts.node() or { return InputKind.unknown }
	l.frames << BodyFrame{ scope: scope, walk: Walk.single(key) }
	colon := parts.token() or { return InputKind.unknown }
	if colon.token != .colon { return InputKind.unknown }
	value := parts.only_node() or { return InputKind.unknown }
	return l.argument_source(value, scope, slot)
}

fn (input Operand) lower(scope ScopeId, mut l BodyLowering) ValueInput {
	mut current := input
	for step := 1; current.node.kind != .name; step++ {
		if l.control.checkpoint(step) { return InputKind.unknown }
		current = l.projection(current, scope) or { break }
	}
	node := current.node
	role := current.role
	if origin := l.atom(node, scope, role) { return origin }
	if call := ast.Invocation.cast(node) {
		l.invocation(call, scope)
		return InputKind.unknown
	}
	if current.needed && l.expression(node, scope) {
		return InputKind.unknown
	}
	if node.kind == .struct_expression {
		return l.construction(node, scope) or { return InputKind.unknown }
	}
	if node.kind in [.array_initializer, .map_expression] {
		return l.container(node, scope) or { return InputKind.unknown }
	}
	if node.kind == .postfix_expression {
		l.children(node, scope, .write)
		return InputKind.unknown
	}
	frame := if node.kind in value_expressions {
		BodyFrame{ scope: scope, action: role, walk: node.children() }
	} else {
		BodyFrame.region(node, scope)
	}
	l.frames << frame
	return InputKind.unknown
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

fn (mut l BodyLowering) container(node Element,
	scope ScopeId) ?ValueOrigin {
	mut outer := TypeLayer.nominal
	if node.kind == .array_initializer {
		l.array(node, scope)
		mut children := node.children()
		children.token()?
		fixed := children.next()?.token != .right_bracket
		outer = if fixed { .fixed_array } else { .array }
	} else {
		l.children(node, scope, .value)
	}
	inner := Children.new[ast.TypeRef](node).first()?
	typ := ShapedType.lower(inner, outer)?
	return l.type_value(typ, scope)
}

fn (mut l BodyLowering) construction(node Element,
	scope ScopeId) ?ValueOrigin {
	mut walk := node.children()
	name := walk.node()?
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
		use := l.direct_member(receiver, .field)
		l.frames << BodyFrame{use, scope, fields.children()}
	}
	return l.project(origin, .construct)
}

fn (mut l BodyLowering) field(node Element, scope ScopeId, owner ReferenceUse) {
	binding := ast.NamedField.cast(node) or {
		l.frames << BodyFrame.region(node, scope)
		return
	}
	id := l.path_part(binding.name, scope, owner)
	l.expected_value(binding.value, scope, ValueOrigin{ root: id })
}

fn (mut l BodyLowering) array(node Element, scope ScopeId) {
	start := l.frames.len
	frame := BodyFrame{
		scope: scope
		walk:  node.prefix(.construction_body)
	}
	l.frames << frame
	fields := node.lookup(.construction_body) or { return }
	for entry in fields.children() {
		l.array_entry(entry, scope)
	}
	l.reverse_frames(start)
}

fn (mut l BodyLowering) array_entry(node Element, parent ScopeId) {
	if node.kind != .field_initializer { return }
	mut values := node.children()
	label := values.token() or { return }
	element := label.matches('init')
	if !element && !label.matches('len') && !label.matches('cap') { return }
	colon := values.token() or { return }
	if colon.token != .colon { return }
	scope := if element { l.scope(parent) } else { parent }
	if element {
		l.locals << Local{'index', scope, l.references.len, .implicit, false}
	}
	frame := BodyFrame{ scope: scope, walk: values }
	l.frames << frame
}
