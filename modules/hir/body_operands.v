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
		l.path_part(key, scope, ReferenceUse{})
	}
	return entry.value
}

fn (context ElementContext) visit(node Element, scope ScopeId,
	mut lowering BodyLowering) {
	if field := KeyValue.read(node, .field_initializer) {
		context.array_field(field, scope, mut lowering)
		return
	}
	value := lowering.element_value(node, scope)
	expected := context.expected or {
		lowering.visit(value, scope, .value)
		return
	}
	lowering.expected_value(value, scope, expected)
}

fn (run &ValueRun) element_context(seed ValueInput,
	mut lowering BodyLowering) ?EnumContext {
	if seed is ValueOrigin {
		return EnumContext{ source: TypeSource(seed) }
	}
	if seed as InputKind != .contextual { return none }
	return lowering.enum_context(run, 1)
}

fn (inputs Operands) finish(run &ValueRun, seed ValueInput,
	mut lowering BodyLowering) {
	scope := run.scope
	if !inputs.needed {
		mut context := ElementContext{}
		if seed is ValueOrigin {
			context = ElementContext{ExpectedType{ source: seed }}
		}
		lowering.frames << BodyFrame{context, scope, inputs.items}
		return
	}
	mut hint := ?EnumContext(none)
	collection := inputs.op is TypeLayer
	if collection {
		hint = run.element_context(seed, mut lowering)
	}
	mut items := inputs.items
	first := lowering.evidence.len
	at := lowering.value_steps.len
	lowering.value_steps << Formula{}
	lowering.evidence << seed
	for turn := 0; ; turn++ {
		if lowering.control.checkpoint(turn) { return }
		node := items.node() or { break }
		value := lowering.element_value(node, scope)
		source := lowering.argument_source(value, scope, hint)
		last := lowering.evidence.last()
		if collection && lowering.same_witness(last, source) { continue }
		lowering.evidence << source
	}
	range := Span{first, lowering.evidence.len}
	lowering.value_steps[at] = Formula{inputs.op, range}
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
	l.frames[start..].reverse_in_place()
	return origin
}

fn (context ElementContext) array_field(field KeyValue, parent ScopeId,
	mut lowering BodyLowering) {
	walk := Walk.single(field.value)
	if field.key.matches('init') {
		scope := lowering.scope(parent)
		visible := lowering.references.len
		index := Local{'index', scope, visible, .implicit, false}
		lowering.locals << index
		lowering.frames << BodyFrame{context, scope, walk}
		return
	}
	if field.key.matches('len') || field.key.matches('cap') {
		lowering.visit(field.value, parent, .value)
	}
}
