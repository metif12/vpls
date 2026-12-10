module hir

import modules.ast { Selector }
import modules.syntax { Element }

struct EnumSite {
	scope ScopeId
	name  Element
}

@[heap]
struct BranchResult {
	run         ValueRun
	conditional bool
mut:
	first ?ValueInput
	rest  []ValueInput
	hint  ?EnumContext
	bare  []EnumSite
}

fn (mut l BodyLowering) start_choice(node Element, run ValueRun,
	subject ValueInput) {
	result := &BranchResult{
		run:         run
		conditional: node.kind == .if_expression
		hint:        l.enum_context(run, 0)
	}
	l.frames << result
	if result.conditional {
		l.conditional(node, run.scope, result)
		return
	}
	patterns := l.patterns(subject, result)
	l.frames << BodyFrame{patterns, run.scope, node.children()}
}

fn (mut l BodyLowering) branch_body(node ?Element, scope ScopeId,
	result ?&BranchResult) {
	body := node or {
		if mut choice := result { choice.record(InputKind.unknown, l) }
		return
	}
	frame := BodyFrame.region(body, scope)
	if choice := result {
		l.frames << BodyFrame{ ...frame, action: choice }
	} else {
		l.frames << frame
	}
}

fn (mut l BodyLowering) conditional(node Element, scope ScopeId,
	result ?&BranchResult) {
	mut branches := node.children()
	condition := branches.node() or {
		l.branch_body(none, scope, result)
		return
	}
	guarded := condition.kind == .guard_expression
	if !guarded && result == none {
		l.children(node, scope, .value)
		return
	}
	block := branches.seek(.block)
	positive := l.scope(scope)
	if other := branches.node() {
		negative := if guarded {
			l.error_scope(scope)
		} else if other.kind == .block {
			l.scope(scope)
		} else {
			scope
		}
		l.branch_body(other, negative, result)
	} else {
		l.branch_body(none, scope, result)
	}
	l.branch_body(block, positive, result)
	origin := if guarded { positive } else { scope }
	l.frames << BodyFrame.region(condition, origin)
}

fn (mut result BranchResult) yield_value(tail Element, scope ScopeId,
	mut lowering BodyLowering) {
	match tail.kind {
		.if_expression {
			lowering.conditional(tail, scope, &result)
			return
		}
		.return_statement, .goto_statement, .break_statement,
		.continue_statement {
			result.record(ValueOrigin{ root: Never{} }, lowering)
			lowering.visit(tail, scope, .value)
			return
		}
		.expression_statement {}
		else {
			result.record(InputKind.unknown, lowering)
			lowering.visit(tail, scope, .value)
			return
		}
	}
	list := tail.lookup(.expression_list) or { tail }
	expr := list.children().only_node() or { list }
	if result.conditional && result.hint == none {
		if name := Selector.implicit(expr) {
			result.bare << EnumSite{scope, name}
			return
		}
	}
	if value := lowering.atom(expr, scope, .value) {
		result.record(value, lowering)
		return
	}
	lowering.value(expr, scope, sink: &result)
}

fn (mut r BranchResult) record(value ValueInput, lowering &BodyLowering) {
	first := r.first or {
		r.first = value
		return
	}
	if first is InputKind && first != .contextual { return }
	if value is ValueOrigin && value.root is Never { return }
	concrete := first is ValueOrigin && first.root !is Never
	if !concrete {
		r.first = value
		r.rest.clear()
		return
	}
	if value is ValueOrigin {
		last := r.rest[r.rest.len - 1] or { first }
		if !lowering.same_witness(last, value) { r.rest << value }
		return
	}
	if value as InputKind == .contextual { return }
	r.first = value
	r.rest.clear()
}

fn (mut result BranchResult) merge(mut lowering BodyLowering) ValueInput {
	first := result.first or { return InputKind.unknown }
	if first !is ValueOrigin { return first }
	if result.rest.len == 0 && first.plain() { return first }
	start := lowering.evidence.len
	lowering.evidence << first
	lowering.evidence << result.rest
	range := Span{start, lowering.evidence.len}
	formula := Formula{Operator.choice, range}
	value := lowering.formula(formula, result.run.scope)
	result.first = value
	result.rest.clear()
	return value
}

fn (mut r BranchResult) context(mut lowering BodyLowering) ?EnumContext {
	if hint := r.hint { return hint }
	seed := r.merge(mut lowering)
	if seed !is ValueOrigin { return none }
	if seed.root is Never { return none }
	r.hint = EnumContext{ source: TypeSource(seed) }
	return r.hint
}

fn (mut result BranchResult) finish(mut lowering BodyLowering) ?ValueInput {
	if result.bare.len == 0 { return result.merge(mut lowering) }
	hint := result.context(mut lowering) or {
		return ValueInput(InputKind.unknown)
	}
	mut seen := ?map[string]bool(none)
	if result.bare.len > 1 { seen = map[string]bool{} }
	for i, site in result.bare {
		if lowering.control.checkpoint(i) { return none }
		value := hint.member(site.name, site.scope, mut lowering)
		if seen != none {
			name := site.name.borrowed_text()
			if name in seen { continue }
			seen[name] = true
		}
		result.record(value, lowering)
	}
	return result.merge(mut lowering)
}
