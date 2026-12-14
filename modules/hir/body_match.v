module hir

import modules.ast { MatchInputs, Selector, VariantPattern }
import modules.syntax { Element }

struct Patterns {
	use    ReferenceUse
	result ?&BranchResult
}

fn (patterns Patterns) visit(node Element, scope ScopeId,
	mut state BodyLowering) {
	if node.kind == .match_branch {
		patterns.arm(node, state.scope(scope), mut state)
		return
	}
	if node.kind == .match_patterns {
		state.frames << BodyFrame{patterns, scope, node.children()}
		return
	}
	if token := Selector.implicit(node) {
		state.path_part(token, scope, patterns.use)
		return
	}
	state.visit(node, scope, .value)
}

fn (patterns Patterns) arm(node Element, scope ScopeId,
	mut state BodyLowering) {
	state.branch_body(node.lookup(.block), scope, patterns.result)
	head := node.lookup(.match_patterns) or { return }
	arm := VariantPattern.cast(head) or {
		state.frames << BodyFrame{patterns, scope, head.children()}
		return
	}
	owner := state.nominal(arm.owner, scope)
	variant := state.direct_member(owner, .callee, .reference)
	id := state.path_part(arm.name, scope, variant)
	use := patterns.use
	if use.source != .none { state.patterns.append(id, use) }
	binding := state.binding(arm.binding, .pattern, scope) or { return }
	origin := ValueOrigin{ root: id }
	state.local_type(binding, state.project(origin, .payload))
}

fn (mut l BodyLowering) match_subject(node Element, scope ScopeId) {
	inputs := MatchInputs.cast(node) or {
		l.children(node, scope, .value)
		return
	}
	l.value(inputs.subject, scope, sink: inputs.patterns())
}

fn (mut l BodyLowering) patterns(subject ValueInput,
	result ?&BranchResult) Patterns {
	mut use := ReferenceUse{ kind: .pattern }
	if subject is ValueOrigin { use = l.member(.pattern, source: subject) }
	return Patterns{use, result}
}
