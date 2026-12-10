module parser

import modules.syntax { Kind, Marker }

fn (mut p Parser) lifetime() {
	marker := p.open()
	p.take(.identifier)
	p.builder.complete(marker, .lifetime)
}

struct TypeOperand {
	marker Marker @[required]
	kind   Kind
	mode   TypeMode
}

fn (operand TypeOperand) resume(mut state Parser) Dispatch {
	state.expect(.right_bracket)
	node := Node{operand.marker, operand.kind}
	return state.wrap(node, operand.mode)
}

enum TypeMode as u8 {
	normal
	literal
	parameter
}

fn (mode TypeMode) resume(mut state Parser) Dispatch {
	marker := state.builder.start()
	if state.current() == .caret {
		state.lifetime()
		node := Node{marker, .lifetime_type}
		if state.type_start() {
			return state.wrap(node, mode)
		}
		return state.complete(marker, node.kind)
	}
	keyword := state.current()
	if keyword in [.kw_struct, .kw_union] && state.peek() == .left_brace {
		kind := match keyword {
			.kw_struct { Kind.struct_type }
			else { Kind.union_type }
		}
		state.bump()
		return state.aggregate_body(Node{marker, kind})
	}
	if state.declaration_start() {
		state.report(.expected_type, .eof)
		return state.complete(marker, .missing)
	}
	if state.take(.dollar) {
		state.expect_word()
		return state.complete(marker, .named_type)
	}
	if state.current() == .identifier {
		return state.type_name(marker, mode)
	}
	kind := match state.current() {
		.kw_nil, .kw_none { Kind.named_type }
		.ampersand, .logical_and { Kind.reference_type }
		.question { Kind.option_type }
		.bang { Kind.result_type }
		.kw_shared, .kw_atomic, .kw_mut { Kind.modified_type }
		.ellipsis { Kind.variadic_type }
		.left_bracket { Kind.array_type }
		.left_paren { Kind.parenthesized_type }
		.kw_fn { Kind.function_type }
		.kw_typeof { Kind.typeof_type }
		else { return state.operand_error(marker, .expected_type) }
	}
	if kind == .named_type {
		state.bump()
		return state.complete(marker, kind)
	}
	if kind == .array_type {
		return state.type_array(marker, mode)
	}
	if kind in [.parenthesized_type, .function_type, .typeof_type] {
		return state.type_parentheses(marker, kind)
	}
	return state.type_prefix(Node{marker, kind}, mode)
}

fn (mut p Parser) type_array(marker Marker, mode TypeMode) Dispatch {
	p.bump()
	if p.current() == .right_bracket {
		return p.type_prefix(Node{marker, .array_type}, mode)
	}
	operand := TypeOperand{marker, .fixed_array_type, mode}
	if p.take(.range) {
		return operand.resume(mut p)
	}
	return p.wrap(operand, Expression{})
}

fn (mut p Parser) type_parentheses(marker Marker, kind Kind) Dispatch {
	if kind == .typeof_type {
		p.bump()
		p.expect(.left_paren)
		finish := Rule[Marker](Parser.typeof_end)
		return p.then(Expression{}, marker, finish)
	}
	if kind == .function_type {
		p.bump()
		return p.function_parameters(Node{marker, kind})
	}
	p.expect(.left_paren)
	return Sequence{ marker: marker, kind: kind }
}

fn (mut p Parser) typeof_end(marker Marker) Dispatch {
	p.expect(.right_paren)
	p.type_qualification()
	return p.complete(marker, .typeof_type)
}

fn (mut p Parser) type_prefix(node Node, mode TypeMode) Dispatch {
	p.bump()
	optional := match node.kind {
		.option_type, .result_type { true }
		.thread_type, .channel_type, .variadic_type { true }
		else { false }
	}
	ended := p.line_break || p.declaration_start()
	if optional && (ended || !p.type_start()) {
		return node.resume(mut p)
	}
	return p.wrap(node, mode)
}

fn (mut p Parser) type_name(marker Marker, mode TypeMode) Dispatch {
	kind := p.type_head(p.cursor)
	if kind in [.channel_type, .thread_type] {
		inner := if mode == .parameter { TypeMode.normal } else { mode }
		return p.type_prefix(Node{marker, kind}, inner)
	}
	p.bump()
	if kind == .map_type && p.take(.left_bracket) {
		operand := TypeOperand{marker, .map_type, .normal}
		return p.wrap(operand, TypeMode.normal)
	}
	if mode == .parameter && p.parameter_type_follows() {
		if p.line_break { return p.complete(marker, .named_type) }
		p.builder.complete(marker, .parameter_name)
		return TypeMode.normal
	}
	if kind == .map_type { return p.complete(marker, .named_type) }
	name := match p.current() {
		.dot { Kind.qualified_type }
		else { Kind.named_type }
	}
	p.type_qualification()
	left := p.builder.complete(marker, name)
	if p.current() != .left_bracket {
		return p.emit(left)
	}
	if mode == .literal && !p.generic_before_literal() {
		return p.emit(left)
	}
	generic := p.builder.precede(left)
	p.bump()
	p.pending << Entry{Parser.generic_member}
	return Sequence{ marker: generic, kind: .generic_type }
}

fn (mut p Parser) generic_member() Dispatch {
	if p.current() != .dot || p.line_break { return p.advance() }
	marker := p.builder.precede(p.completed())
	p.type_qualification()
	return p.complete(marker, .qualified_type)
}

fn (mut p Parser) type_qualification() {
	for p.take(.dot) { p.expect_word() }
}

fn (p &Parser) type_start() bool {
	return match p.current() {
		.identifier, .ampersand, .logical_and, .question, .bang, .caret { true }
		.left_bracket, .left_paren, .kw_fn, .kw_typeof { true }
		.kw_shared, .kw_atomic, .kw_mut, .kw_nil, .kw_none, .ellipsis { true }
		.kw_struct, .kw_union { true }
		else { false }
	}
}
