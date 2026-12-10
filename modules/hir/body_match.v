module hir

import modules.ast { MatchInputs, Selector, VariantPattern }
import modules.syntax { Element }

struct Patterns {
	use    ReferenceUse
	result ?&BranchResult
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
	l.branch_body(node.lookup(.block), scope, patterns.result)
	head := node.lookup(.match_patterns) or { return }
	arm := VariantPattern.cast(head) or {
		l.frames << BodyFrame{patterns, scope, head.children()}
		return
	}
	owner := l.nominal(arm.owner, scope)
	variant := l.direct_member(owner, .callee, .reference)
	id := l.path_part(arm.name, scope, variant)
	use := patterns.use
	if use.source != .none { l.patterns.append(id, use) }
	binding := l.binding(arm.binding, .pattern, scope) or { return }
	l.local_type(binding, l.project(ValueOrigin{ root: id }, .payload))
}
