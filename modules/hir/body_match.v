module hir

import modules.ast { MatchInputs, Selector, VariantPattern }
import modules.syntax { Element, Walk }

struct Patterns {
	use    ReferenceUse
	result ?&MatchResult
}

type MatchContext = InputSlot | TypeSource

@[heap]
struct MatchResult {
	run ValueRun
mut:
	first int = -1
	hint  ?MatchContext
}

fn (mut l BodyLowering) match_subject(node Element, scope ScopeId) {
	inputs := MatchInputs.cast(node) or {
		l.children(node, scope, .value)
		return
	}
	l.value(inputs.subject, scope, sink: inputs.patterns)
}

fn (mut l BodyLowering) patterns(subject ValueInput,
	result ?&MatchResult) Patterns {
	mut use := ReferenceUse{ kind: .pattern }
	if subject is ValueOrigin { use = l.member(.pattern, subject) }
	return Patterns{use, result}
}

fn (mut l BodyLowering) pattern(node Element, scope ScopeId,
	patterns Patterns) {
	if node.kind == .match_branch {
		l.match_arm(node, l.scope(scope), patterns)
		return
	}
	if node.kind == .match_patterns {
		l.frames << BodyFrame{patterns, scope, node.children()}
		return
	}
	if token := Selector.implicit(node) {
		l.path_part(token, scope, patterns.use)
		return
	}
	l.visit(node, scope, .value)
}

fn (mut l BodyLowering) match_arm(node Element, scope ScopeId,
	patterns Patterns) {
	mut body := FrameAction(ReferenceKind.value)
	if mut result := patterns.result {
		if result.first < 0 { result.first = l.pending.len }
		body = result
	}
	if block := node.lookup(.block) {
		l.frames << BodyFrame{body, scope, block.children()}
	} else if patterns.result != none {
		l.pending << InputKind.unknown
	}
	head := node.lookup(.match_patterns) or { return }
	arm := VariantPattern.cast(head) or {
		l.frames << BodyFrame{patterns, scope, head.children()}
		return
	}
	owner := l.nominal(arm.owner, scope)
	variant := l.direct_member(owner, .callee)
	id := l.path_part(arm.name, scope, variant)
	use := patterns.use
	if use.source != .none { l.patterns.append(id, use) }
	binding := l.binding(arm.binding, .pattern, scope) or { return }
	l.local_type(binding, l.project(ValueOrigin{ root: id }, .payload))
}

fn (mut l BodyLowering) start_match(nodes Walk, run ValueRun,
	subject ValueInput) {
	result := &MatchResult{ run: run, hint: run.context(mut l) }
	patterns := l.patterns(subject, result)
	l.frames << result
	l.frames << BodyFrame{patterns, run.scope, nodes}
}

fn (run ValueRun) context(mut l BodyLowering) ?MatchContext {
	if l.value_steps.len > run.base {
		step := l.value_steps.last()
		if step !is InputSlot { return none }
		return if step.call != none { MatchContext(step) } else { none }
	}
	mut target := run.target or { return none }
	match mut target {
		ExpectedValue { return MatchContext(target.expected) }
		&MatchResult { return target.enum_context(mut l) }
		else { return none }
	}
}

fn (mut result MatchResult) yield_value(tail Element, scope ScopeId,
	mut l BodyLowering) {
	match tail.kind {
		.return_statement, .goto_statement, .break_statement,
		.continue_statement {
			l.visit(tail, scope, .value)
			return
		}
		.expression_statement {}
		else {
			l.pending << InputKind.unknown
			l.visit(tail, scope, .value)
			return
		}
	}
	list := tail.lookup(.expression_list) or { tail }
	expr := list.children().only_node() or { list }
	if value := l.atom(expr, scope, .value) {
		l.pending << value
		return
	}
	if token := Selector.implicit(expr) {
		hint := result.enum_context(mut l) or {
			l.pending << InputKind.unknown
			return
		}
		if hint is InputSlot {
			hint.expect_member(token, scope)
			l.pending << InputKind.contextual
			return
		}
		use := l.member(.implicit_member, hint as TypeSource)
		id := l.path_part(token, scope, use)
		l.pending << ValueOrigin{ root: id }
		return
	}
	l.value(expr, scope, sink: &result)
}

fn (mut result MatchResult) enum_context(mut l BodyLowering) ?MatchContext {
	if hint := result.hint { return hint }
	if l.pending.len == result.first { return none }
	seed := result.take_result(mut l)
	l.pending << seed
	if seed !is ValueOrigin { return none }
	result.hint = MatchContext(TypeSource(seed))
	return result.hint
}

fn (result &MatchResult) take_result(mut l BodyLowering) ValueInput {
	first := result.first
	if first < 0 { return InputKind.unknown }
	defer { l.pending.trim(first) }
	end := l.pending.len
	if end == first { return ValueOrigin{ root: Never{} } }
	if end == first + 1 {
		only := l.pending[first]
		if only !is ValueOrigin { return only }
		if only.plain() { return only }
	}
	start := l.evidence.len
	for slot in first .. end {
		input := l.pending[slot]
		if input is InputKind && input == .contextual { continue }
		l.evidence << input
	}
	if start == l.evidence.len { return InputKind.contextual }
	range := Span{start, l.evidence.len}
	return l.computed(Formula{result.run.scope, .choice, range})
}
