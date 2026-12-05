module hir

import modules.ast { Invocation, Selector }
import modules.lexer { Identifier }
import modules.syntax { Element, Walk }

struct ArgumentMember {
	slot  int
	scope ScopeId
	name  Element
}

struct CallInputs {
	scope ScopeId
mut:
	range   Span
	sites   ?ast.Arguments
	members []ArgumentMember
}

struct InputSlot {
	index int
	call  ?&CallInputs
}

fn (slot InputSlot) expect_member(name Element, scope ScopeId) {
	mut call := slot.call or { return }
	call.members << ArgumentMember{slot.index, scope, name}
}

const element_locals = ['it']
const comparison_locals = ['a', 'b']

fn (mut l BodyLowering) argument_scope(call Invocation,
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

fn (mut l BodyLowering) invocation(call Invocation, scope ScopeId) {
	inner := l.argument_scope(call, scope)
	mut inputs := &CallInputs{ scope: inner }
	l.value_steps << inputs
	l.value_steps << Operand{ node: call.callee, role: .callee }
	if inner != scope { l.value_steps << scope }
	start := l.evidence.len
	mut sites := l.check_types
	for arg in call.inputs() {
		if start + arg.slot < l.evidence.len { continue }
		slot := InputSlot{l.evidence.len, inputs}
		source := l.argument_source(arg.value, inner, slot)
		l.evidence << source
		if arg.value.kind == .field_initializer { sites = true }
	}
	if inner != scope { l.value_steps << inner }
	inputs.range = Span{start, l.evidence.len}
	if sites { inputs.sites = call.inputs() }
}

fn (mut l BodyLowering) argument_source(node Element, scope ScopeId,
	slot InputSlot) ValueInput {
	if node.kind == .token { return InputKind.unknown }
	if node.kind == .field_initializer { return InputKind.contextual }
	if token := Selector.implicit(node) {
		slot.expect_member(token, scope)
		return InputKind.contextual
	}
	if origin := l.atom(node, scope, .value) { return origin }
	if node.kind == .argument && node.after(.ellipsis) != none {
		l.children(node, scope, .value)
		return InputKind.spread
	}
	mutable := node.kind == .argument && node.after(.kw_mut) != none
	mut expr := node
	if mutable { expr = node.children().only_node() or { node } }
	role := if mutable { ReferenceKind.write } else { .value }
	l.value_steps << slot
	l.value_steps << Operand{ node: expr, role: role }
	return InputKind.unknown
}

fn (l &BodyLowering) call_target(callee ValueOrigin) ?ReferenceId {
	id := callee.reference()?
	if l.references[id.index].kind != .callee { return none }
	if callee.plain() { return id }
	if callee.end - callee.start != 1 { return none }
	use := l.projections[callee.start]
	return if use in [.specialize, .application] { id } else { none }
}

fn (inputs &CallInputs) bind(callee ValueOrigin, mut l BodyLowering) {
	scope := inputs.scope
	if id := l.call_target(callee) {
		l.actuals.append(id, Formula{scope, .call, inputs.range})
	}
	for member in inputs.members {
		slot := ArgumentSlot{callee, member.slot - inputs.range.start}
		use := l.member(.implicit_member, slot)
		l.path_part(member.name, member.scope, use)
	}
	args := inputs.sites or { return }
	l.required.include(callee.root)
	start := l.frames.len
	mut owner := ReferenceUse{ kind: .field }
	for arg in args {
		slot := ArgumentSlot{callee, arg.slot}
		if arg.value.kind == .field_initializer {
			if owner.source == .none { owner = l.member(.field, slot) }
			field := Walk.single(arg.value)
			l.frames << BodyFrame{owner, scope, field}
			continue
		}
		if !l.check_types { continue }
		actual := l.evidence[inputs.range.start + arg.slot]
		if actual !is ValueOrigin { continue }
		range := Span{arg.value.start, arg.value.trimmed_end()}
		l.checks << TypeCheck{range, slot, actual as ValueOrigin}
	}
	l.reverse_frames(start)
}
