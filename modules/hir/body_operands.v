module hir

import modules.ast { KeyValue }
import modules.syntax { Element, Walk }

struct ElementContext {
	expected ?ExpectedType
}

struct Operands {
	op Operation
mut:
	items  Walk
	needed bool = true
}

fn (input Operand) operands() ?Operands {
	node := input.node
	if node.kind != .binary_expression {
		view := Collection.read(node)?
		mut layer := TypeLayer(view.kind)
		if input.needed { layer = view.shape()? }
		return Operands{layer, view.items, input.needed}
	}
	if !input.needed { return none }
	items := node.children()
	mut operator := items
	op := match operator.token()?.token {
		.plus { Operator.add }
		.minus, .star, .slash { Operator.arithmetic }
		.percent, .pipe, .caret, .ampersand { Operator.integral }
		else { return none }
	}
	return Operands{op, items, true}
}

fn (mut l BodyLowering) element_value(node Element, scope ScopeId) Element {
	entry := KeyValue.read(node, .map_entry) or { return node }
	key := entry.key
	if key.kind != .token {
		l.frames << BodyFrame.region(key, scope)
	} else if key.token.is_binding_name() {
		l.path_part(key, scope, kind: .value)
	}
	return entry.value
}

fn (context ElementContext) visit(node Element, scope ScopeId,
	mut l BodyLowering) {
	if field := KeyValue.read(node, .field_initializer) {
		context.array_field(field, scope, mut l)
		return
	}
	value := l.element_value(node, scope)
	expected := context.expected or {
		l.visit(value, scope, .value)
		return
	}
	l.expected_value(value, scope, expected)
}

fn (run &ValueRun) element_context(seed ValueInput,
	mut l BodyLowering) ?EnumContext {
	if seed is ValueOrigin {
		return EnumContext{ source: TypeSource(seed) }
	}
	if seed as InputKind != .contextual { return none }
	return run.context(1, mut l)
}

fn (l &BodyLowering) same_element(a ValueInput, b ValueInput) bool {
	if a !is ValueOrigin { return false }
	if b !is ValueOrigin { return false }
	previous, current := a as ValueOrigin, b as ValueOrigin
	if !previous.plain() || !current.plain() { return false }
	left, right := previous.root, current.root
	if left is Literal { return right is Literal && left == right }
	if left !is ReferenceId || right !is ReferenceId { return false }
	ref := l.references[left.index]
	return ref.kind == .implicit_member && ref == l.references[right.index]
}

fn (inputs Operands) finish(run &ValueRun, seed ValueInput,
	mut l BodyLowering) {
	scope := run.scope
	if !inputs.needed {
		mut context := ElementContext{}
		if seed is ValueOrigin {
			context = ElementContext{ExpectedType{ source: seed }}
		}
		l.frames << BodyFrame{context, scope, inputs.items}
		return
	}
	mut hint := ?EnumContext(none)
	collection := inputs.op is TypeLayer
	if collection {
		hint = run.element_context(seed, mut l)
	}
	mut items := inputs.items
	first := l.evidence.len
	at := l.value_steps.len
	l.value_steps << Formula{}
	l.evidence << seed
	for turn := 0; ; turn++ {
		if l.control.checkpoint(turn) { return }
		node := items.node() or { break }
		value := l.element_value(node, scope)
		source := l.argument_source(value, scope, hint)
		if collection && l.same_element(l.evidence.last(), source) {
			continue
		}
		l.evidence << source
	}
	range := Span{first, l.evidence.len}
	l.value_steps[at] = Formula{inputs.op, range}
}

fn (mut l BodyLowering) container(node Element,
	scope ScopeId) ?ValueOrigin {
	origin := if typ := ShapedType.constructed(node) {
		?ValueOrigin(l.type_value(typ, scope))
	} else {
		none
	}
	mut context := ElementContext{}
	if origin != none {
		context = ElementContext{ExpectedType{origin, 1}}
	}
	start := l.frames.len
	for child in node.children() {
		if child.kind == .token { continue }
		if child.kind in [.construction_body, .array_literal] {
			l.frames << BodyFrame{context, scope, child.children()}
			continue
		}
		l.frames << BodyFrame.region(child, scope)
	}
	l.reverse_frames(start)
	return origin
}

fn (context ElementContext) array_field(field KeyValue, parent ScopeId,
	mut l BodyLowering) {
	walk := Walk.single(field.value)
	if field.key.matches('init') {
		scope := l.scope(parent)
		index := Local{'index', scope, l.references.len, .implicit, false}
		l.locals << index
		l.frames << BodyFrame{context, scope, walk}
		return
	}
	if field.key.matches('len') || field.key.matches('cap') {
		l.visit(field.value, parent, .value)
	}
}
