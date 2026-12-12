module hir

import modules.ast { Invocation, NamePath, Selector }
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

struct GuardRegion {
	branch Span
	other  ?Element
	right  Span
}

fn (r GuardRegion) through(right Element) GuardRegion {
	tail := Span{right.start, int_max(r.right.end, right.end)}
	return GuardRegion{ ...r, right: tail }
}

struct OptionGuard {
	GuardRegion
	path  NamePath
	scope ScopeId
}

struct Condition {
	node Element
	yes  GuardRegion
	no   GuardRegion
}

fn Condition.from(test Element, then ?Element, other ?Element) ?Condition {
	if test.kind !in [.binary_expression, .group_expression] {
		return none
	}
	block := then?
	end := if branch := other { branch.end } else { block.end }
	positive := Span{block.start, block.end}
	negative := Span{block.end, end}
	yes := GuardRegion{positive, other, Span{}}
	no := GuardRegion{negative, block, Span{}}
	return Condition{test, yes, no}
}

fn (mut l BodyLowering) narrow(condition Condition, scope ScopeId) {
	mut current := condition
	mut work := []Condition{}
	for step := 0; ; step++ {
		if l.control.checkpoint(step) { return }
		if guard := current.guard(scope, mut work) { l.guards << guard }
		if work.len == 0 { break }
		current = work.pop()
	}
}

fn (c Condition) guard(scope ScopeId, mut work []Condition) ?OptionGuard {
	expr := c.node.ungroup()?
	if expr.kind != .binary_expression { return none }
	mut parts := expr.children()
	left := parts.node()?
	op := parts.token()?.token
	right := parts.node()?
	if op == .logical_and {
		work << Condition{ node: right, yes: c.yes }
		work << Condition{ node: left, yes: c.yes.through(right) }
		return none
	}
	if op == .logical_or {
		work << Condition{ node: right, no: c.no }
		work << Condition{ node: left, no: c.no.through(right) }
		return none
	}
	region := match op {
		.equal { c.no }
		.not_equal { c.yes }
		else { return none }
	}
	mut name, mut literal := left, right
	if left.kind == .literal { name, literal = right, left }
	if literal.kind != .literal { return none }
	literal.after(.kw_none)?
	return OptionGuard{region, NamePath.access(name)?, scope}
}

const known_present = &Refinement{}

struct AssignmentValue {
	end   int
	proof ?&Refinement
}

enum PathUse {
	read
	write
	replace_parent
}

fn (g OptionGuard) access(body &Body, start int) ?(ReferenceId, PathUse) {
	sites := body.reference_sites.ordered
	mut id := sites[start].id
	for slot, member in g.path.members {
		if body.reference(id).kind == .write { return id, .replace_parent }
		next := sites[start + slot + 1] or { return none }
		ref := body.reference(next.id)
		if ref.source !in [.path, .reference] { return none }
		if ref.slot != id.index { return none }
		if ref.name != member.borrowed_text() { return none }
		id = next.id
	}
	if body.reference(id).kind == .write { return id, .write }
	return id, .read
}

struct BranchExit {
	end  int
	call ?ReferenceId
}

fn (g OptionGuard) continuation(body &Body) ?BranchExit {
	block := g.other?
	if block.kind != .block { return none }
	end := int_max(block.end, g.branch.end)
	mut tail := block
	for node in block.children() {
		if node.kind == .return_statement { return BranchExit{end, none} }
		if node.kind != .token { tail = node }
	}
	if tail.kind != .expression_statement { return none }
	list := tail.lookup(.expression_list) or { tail }
	expr := list.children().only_node()?.ungroup()?
	call := Invocation.cast(expr)?
	callee := body.reference_sites.at(call.name()?.start)?.id
	return BranchExit{end, callee}
}

struct GuardFlow {
	OptionGuard
	after ?BranchExit
mut:
	pending AssignmentValue
}

fn (mut f GuardFlow) enter(range Span, scope ScopeId, body &Body) bool {
	if f.branch.contains(range) || f.right.contains(range) { return true }
	next := f.after or { return false }
	if range.start < next.end { return false }
	if !body.contains(f.scope, scope) { return false }
	if f.pending.end >= next.end { return true }
	call := next.call or { return true }
	proof := f.pending.proof or { return true }
	joined := &Refinement{call, proof.value}
	f.pending = AssignmentValue{next.end, joined}
	return true
}

fn (mut l BodyLowering) apply(guard OptionGuard, mut body Body) {
	test := body.reference_sites.at(guard.path.root.start) or { return }
	local := body.resolve(test.id) or { return }
	name := body.local(local).name
	sites := body.reference_sites.ordered
	start := NameSite.first_at(sites, guard.path.terminal().end)
	end := int_max(guard.branch.end, guard.right.end)
	after := guard.continuation(body)
	if next := after {
		if call := next.call { l.required.include(call) }
	}
	mut active := AssignmentValue{0, known_present}
	mut flow := GuardFlow{guard, after, active}
	for slot in start .. sites.len {
		if l.control.checkpoint(slot - start) { return }
		site := sites[slot]
		range := site.selection
		if range.start >= end && after == none { break }
		ref := body.reference(site.id)
		if ref.name != name { continue }
		if !flow.enter(range, ref.scope, body) { continue }
		if body.resolve(site.id) != ?LocalId(local) { continue }
		target, access := guard.access(body, slot) or { continue }
		if range.start >= flow.pending.end { active = flow.pending }
		id := target.index
		if access == .read {
			use := body.references[id]
			proof := active.proof
			body.references[id] = Reference{ ...use, refinement: proof }
			continue
		}
		write := l.writes[id] or { break }
		proof := if access == .write { write.proof } else { none }
		flow.pending = AssignmentValue{write.end, proof}
	}
}

fn (mut l BodyLowering) conditional(node Element, scope ScopeId,
	result ?&BranchResult) {
	mut branches := node.children()
	condition := branches.node() or {
		l.branch_body(none, scope, result)
		return
	}
	block := branches.seek(.block)
	other := branches.node()
	guarded := condition.kind == .guard_expression
	if test := Condition.from(condition, block, other) {
		l.narrow(test, scope)
	}
	positive := l.scope(scope)
	negative := if other == none {
		scope
	} else if guarded {
		l.error_scope(scope)
	} else {
		l.scope(scope)
	}
	l.branch_body(other, negative, result)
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
