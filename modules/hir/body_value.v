module hir

import modules.lexer { Identifier }
import modules.ast { Children, NamePath, NominalHead, Selector }
import modules.syntax { Element, Walk }

pub enum ValueUse as u8 {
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

const element_locals = ['it']
const comparison_locals = ['a', 'b']

fn (mut l BodyLowering) argument_scope(call ast.Invocation,
	parent ScopeId) ScopeId {
	member := Selector.cast(call.callee) or { return parent }
	if member.receiver == none { return parent }
	token := member.name() or { return parent }
	names := match Identifier.unescape(token.borrowed_text()) {
		'map', 'filter', 'any', 'all', 'count' { element_locals }
		'sort' { comparison_locals }
		else { return parent }
	}
	mut children := call.arguments
	if first := children.node() {
		if children.node() != none { return parent }
		mut arg := first
		for arg.kind in [.group_expression, .argument] {
			arg = arg.children().only_node() or { return parent }
		}
		if arg.kind in [.function_expression, .lambda_expression] {
			return parent
		}
	}
	scope := l.scope(parent)
	for name in names {
		l.locals << Local{name, scope, l.references.len, .contextual, false}
	}
	return scope
}

pub enum Literal as u8 {
	integer
	floating
	boolean
	text
	rune_value
	c_string
}

pub type ValueRoot = Literal | ReferenceId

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

pub struct MatchedValue {
pub:
	origin ValueOrigin
}

pub struct ArgumentSlot {
pub:
	callee ValueOrigin
	index  int
}

pub type ExpectedType = ArgumentSlot | FunctionResult | MatchedValue | ValueOrigin

pub fn (want ExpectedType) input() ?ValueOrigin {
	return match want {
		ValueOrigin { want }
		MatchedValue { want.origin }
		ArgumentSlot { want.callee }
		FunctionResult { none }
	}
}

pub struct TypeCheck {
pub:
	range    Span
	expected ExpectedType
	actual   ValueOrigin
}

fn (mut l BodyLowering) expected_value(node Element, scope ScopeId,
	expected ExpectedType) {
	if token := Selector.implicit(node) {
		l.implicit(token, scope, expected)
		return
	}
	if !l.work.check_types {
		l.work.frames << BodyFrame.region(node, scope)
		return
	}
	if expected is ValueOrigin { l.require_value(expected) }
	actual := l.value(node, scope) or { return }
	l.require_value(actual)
	range := Span{node.start, node.trimmed_end()}
	l.work.checks << TypeCheck{range, expected, actual}
}

pub enum ArgumentKind as u8 {
	unknown
	spread
	contextual
}

pub type ArgumentSource = ValueOrigin | ArgumentKind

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

fn (mut l BodyLowering) implicit(token Element, scope ScopeId,
	expected ExpectedType) {
	if input := expected.input() { l.require_value(input) }
	id := l.path_part(token, scope, kind: .implicit_member)
	l.expectations.append(id, expected)
}

pub enum Operation as u8 {
	call
	array
	add
	arithmetic
	integral
	mapping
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
	role   ReferenceKind
	needed bool = true
}

struct Operand {
	node    Element
	request ValueRequest
}

struct MemberStep {
	site Element
	role ReferenceKind
}

struct Specialization {
	arguments Walk
	use       ValueUse
}

struct CallInputs {
	scope ScopeId
	range Span
	sites ?ast.Arguments
}

type InputSlot = int

type ValueStep = ScopeId
	| Operand
	| MemberStep
	| Specialization
	| CallInputs
	| InputSlot
	| Formula
	| ValueUse

fn (mut l BodyLowering) value(node Element, scope ScopeId,
	request ValueRequest) ?ValueOrigin {
	if node.kind == .name { return l.atom(node, scope, request.role) }
	mut work := l.work
	work.value_steps.clear()
	mut active := scope
	mut origin := l.read_operand(Operand{node, request}, scope)
	for turn := 0; work.value_steps.len > 0; turn++ {
		if work.control.checkpoint(turn) { return none }
		step := work.value_steps.pop()
		if step is ScopeId {
			active = step
			continue
		}
		origin = l.evaluate(step, active, origin)
	}
	return origin
}

fn (mut l BodyLowering) evaluate(step ValueStep, scope ScopeId,
	value ?ValueOrigin) ?ValueOrigin {
	if step is Operand { return l.read_operand(step, scope) }
	if step is Formula {
		id := ReferenceId{l.references.len}
		l.references << Reference{ scope: scope, kind: .computed }
		l.actuals.append(id, step)
		return ValueOrigin{ root: id }
	}
	origin := value?
	if step is MemberStep {
		use := l.member(step.role, origin)
		id := l.path_part(step.site, scope, use)
		return ValueOrigin{ root: id }
	}
	if step is InputSlot {
		l.evidence[int(step)] = origin
		return none
	}
	if step is CallInputs {
		l.bind_arguments(step, origin)
		return l.project(origin, .call)
	}
	if step is Specialization {
		if id := origin.direct_reference() { l.specialize(id, step.arguments) }
		return l.project(origin, step.use)
	}
	return l.project(origin, step as ValueUse)
}

fn (mut l BodyLowering) projection(input Operand, scope ScopeId) ?Operand {
	node := input.node
	if member := Selector.cast(node) {
		child := member.receiver?
		l.work.value_steps << MemberStep{member.site, input.request.role}
		return Operand{child, ValueRequest{}}
	}
	if node.kind in [.group_expression, .expression_list] {
		return Operand{node.children().only_node()?, input.request}
	}
	if node.kind == .or_expression {
		child := l.handler(node, scope)?
		l.work.value_steps << ValueUse.unwrap
		return Operand{child, ValueRequest{}}
	}
	mut use := ValueUse.from(node)?
	mut children := node.children()
	child := children.node()?
	if use in [.index, .application] {
		use = use.indexed(children)?
		l.work.frames << BodyFrame{ scope: scope, walk: children }
	}
	if use in [.application, .specialize] {
		l.work.value_steps << Specialization{children, use}
		role := input.request.role
		return Operand{child, ValueRequest{ role: role }}
	}
	l.work.value_steps << use
	return Operand{child, ValueRequest{}}
}

fn (mut l BodyLowering) expression(node Element, scope ScopeId) bool {
	op := Operation.from(node) or { return false }
	mut root := node
	if op == .mapping { root = node.lookup(.construction_body) or { node } }
	at := l.work.value_steps.len
	first := l.evidence.len
	l.work.value_steps << Formula{ scope: scope }
	for child in root.children() {
		if child.kind == .token { continue }
		source := if child.kind == .map_entry {
			l.map_value(child, scope)
		} else {
			l.argument_source(child, scope)
		}
		l.evidence << source
	}

	l.work.value_steps[at] = Formula{scope, op, Span{first, l.evidence.len}}
	return true
}

fn (mut l BodyLowering) map_value(entry Element, scope ScopeId) ArgumentSource {
	mut parts := entry.children()
	key := parts.node() or { return ArgumentKind.unknown }
	l.work.frames << BodyFrame{ scope: scope, walk: Walk.single(key) }
	colon := parts.token() or { return ArgumentKind.unknown }
	if colon.token != .colon { return ArgumentKind.unknown }
	value := parts.only_node() or { return ArgumentKind.unknown }
	return l.argument_source(value, scope)
}

fn (mut l BodyLowering) invocation(call ast.Invocation, scope ScopeId) {
	steps := l.work.value_steps.len
	l.work.value_steps << ValueUse.call
	l.work.value_steps << Operand{call.callee, ValueRequest{ role: .callee }}
	inner := l.argument_scope(call, scope)
	if inner != scope { l.work.value_steps << scope }
	start := l.evidence.len
	mut sites := l.work.check_types
	for arg in call.inputs() {
		if start + arg.slot < l.evidence.len { continue }
		source := l.argument_source(arg.value, inner)
		l.evidence << source
		if source is ArgumentKind && source == .contextual { sites = true }
	}
	if inner != scope { l.work.value_steps << inner }
	range := Span{start, l.evidence.len}
	args := if sites { ?ast.Arguments(call.inputs()) } else { none }
	l.work.value_steps[steps] = CallInputs{inner, range, args}
}

fn (mut l BodyLowering) argument_source(node Element,
	scope ScopeId) ArgumentSource {
	if node.kind == .token { return ArgumentKind.unknown }
	if node.kind == .field_initializer { return ArgumentKind.contextual }
	if Selector.implicit(node) != none { return ArgumentKind.contextual }
	if origin := l.atom(node, scope, .value) { return origin }
	if node.kind == .argument && node.after(.ellipsis) != none {
		l.children(node, scope, .value)
		return ArgumentKind.spread
	}
	mutable := node.kind == .argument && node.after(.kw_mut) != none
	expr := if mutable { node.children().only_node() or { node } } else { node }
	role := if mutable { ReferenceKind.write } else { .value }
	l.work.value_steps << InputSlot(l.evidence.len)
	l.work.value_steps << Operand{expr, ValueRequest{ role: role }}
	return ArgumentKind.unknown
}

fn (l &BodyLowering) call_target(callee ValueOrigin) ?ReferenceId {
	id := callee.reference()?
	if l.references[id.index].kind != .callee { return none }
	if callee.plain() { return id }
	if callee.end - callee.start != 1 { return none }
	use := l.projections[callee.start]
	return if use in [.specialize, .application] { id } else { none }
}

fn (mut l BodyLowering) bind_arguments(inputs CallInputs, callee ValueOrigin) {
	scope := inputs.scope
	if id := l.call_target(callee) {
		l.actuals.append(id, Formula{scope, .call, inputs.range})
	}
	args := inputs.sites or { return }
	l.require_value(callee)
	start := l.work.frames.len
	mut owner := ReferenceUse{ kind: .field }
	for arg in args {
		slot := ArgumentSlot{callee, arg.slot}
		if arg.value.kind == .field_initializer {
			if owner.source == .none { owner = l.member(.field, slot) }
			l.work.frames << BodyFrame{scope, owner, Walk.single(arg.value)}
			continue
		}
		if token := Selector.implicit(arg.value) {
			l.implicit(token, scope, slot)
			continue
		}
		if !l.work.check_types { continue }
		actual := l.evidence[inputs.range.start + arg.slot]
		if actual !is ValueOrigin { continue }
		range := Span{arg.value.start, arg.value.trimmed_end()}
		l.work.checks << TypeCheck{range, slot, actual as ValueOrigin}
	}
	l.work.reverse_frames(start)
}

fn (mut l BodyLowering) read_operand(input Operand, scope ScopeId) ?ValueOrigin {
	mut current := input
	for step := 1; current.node.kind != .name; step++ {
		if l.work.control.checkpoint(step) { return none }
		current = l.projection(current, scope) or { break }
	}
	node := current.node
	role := current.request.role
	if call := ast.Invocation.cast(node) {
		l.invocation(call, scope)
		return none
	}
	if current.request.needed && l.expression(node, scope) { return none }
	if origin := l.atom(node, scope, role) { return origin }
	if node.kind == .struct_expression { return l.construction(node, scope) }
	if node.kind in [.array_initializer, .map_expression] {
		return l.container(node, scope)
	}
	if node.kind == .postfix_expression {
		l.children(node, scope, .write)
		return none
	}
	frame := if node.kind in value_expressions {
		BodyFrame{scope, role, node.children()}
	} else {
		BodyFrame.region(node, scope)
	}
	l.work.frames << frame
	return none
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
		l.work.frames << BodyFrame{ scope: scope, walk: walk }
		typ := BodyFrame{scope, ReferenceKind.type_name, Walk.single(name)}
		l.work.frames << typ
		return none
	}
	receiver := l.nominal(head, scope)
	origin := ValueOrigin{ root: receiver }
	if fields := node.lookup(.construction_body) {
		use := receiver.member(.field)
		l.work.frames << BodyFrame{scope, use, fields.children()}
	}
	return l.project(origin, .construct)
}

fn (mut l BodyLowering) field(node Element, scope ScopeId, owner ReferenceUse) {
	binding := ast.NamedField.cast(node) or {
		l.work.frames << BodyFrame.region(node, scope)
		return
	}
	id := l.path_part(binding.name, scope, owner)
	l.expected_value(binding.value, scope, ValueOrigin{ root: id })
}

fn (mut l BodyLowering) array(node Element, scope ScopeId) {
	start := l.work.frames.len
	frame := BodyFrame{
		scope: scope
		walk:  node.prefix(.construction_body)
	}
	l.work.frames << frame
	fields := node.lookup(.construction_body) or { return }
	for entry in fields.children() {
		l.array_entry(entry, scope)
	}
	l.work.reverse_frames(start)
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
	l.work.frames << frame
}
