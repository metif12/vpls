module parser

import modules.syntax { Marker, Kind }

struct FunctionName {
	marker   Marker @[required]
	receiver bool
}

fn (function FunctionName) resume(mut state Parser) Dispatch {
	foreign := state.foreign_name()
	form := if foreign { Kind.foreign_function } else { .function_declaration }
	node := Node{function.marker, form}
	name := state.builder.start()
	operator := state.operator_name()
	if operator && !function.receiver {
		state.report(.expected_declaration, .identifier)
	}
	if !operator {
		state.expect_word()
		state.type_qualification()
	}
	kind := if operator { Kind.operator_name } else { Kind.declaration_name }
	state.builder.complete(name, kind)
	return state.function_generics(node)
}

fn (mut p Parser) function_declaration(marker Marker) Dispatch {
	p.bump()
	if p.current() != .left_paren {
		return FunctionName{marker, false}.resume(mut p)
	}
	receiver := p.open()
	list := Sequence{ marker: receiver, kind: .receiver }
	function := FunctionName{marker, true}
	return p.wrap(function, list)
}

fn (mut p Parser) function_generics(node Node) Dispatch {
	if p.current() == .left_bracket {
		parameters := Parser.function_parameters
		return p.then(generics, node, parameters)
	}
	return p.function_parameters(node)
}

fn (mut p Parser) function_return(node Node) Dispatch {
	returns := !p.line_break && !p.declaration_start() && p.type_start()
	if node.kind == .function_type {
		if returns { return p.wrap(node, TypeMode.normal) }
		return node.resume(mut p)
	}
	if returns { return p.then(TypeMode.normal, node, Parser.function_body) }
	return p.function_body(node)
}

fn (mut p Parser) function_body(node Node) Dispatch {
	if node.kind == .interface_method {
		return p.then(AttributePlacement.trailing, node, Parser.statement_end)
	}
	if p.current() == .left_brace {
		declaration := node.kind == .function_declaration
		outline := p.entry == .declarations && declaration
		if outline {
			return p.function_outline(node)
		}
		return p.wrap(node, statement_block)
	}
	if node.kind == .function_expression {
		p.expect(.left_brace)
	}
	return node.resume(mut p)
}

fn (mut p Parser) function_outline(node Node) Dispatch {
	mut scan := p.TokenCursor
	mut depth := 1
	mut qualified := false
	mut end := p.cursor
	input := p.input
	for slot in p.cursor + 1 .. input.kinds.len {
		if input.control.checkpoint(slot) { return Finished{} }
		kind := input.kinds[slot]
		if kind == .eof { break }
		if kind.is_trivia() { continue }
		if kind == .right_brace && depth == 1 {
			end = slot
			break
		}
		scan.cursor = slot
		keyword := depth == 1 && !qualified && kind.is_keyword()
		if keyword && scan.declaration_start() && scan.block_boundary() {
			break
		}
		qualified = kind == .dot
		depth += int(kind == .left_brace) - int(kind == .right_brace)
	}
	if end == p.cursor { return p.wrap(node, statement_block) }
	marker := p.open()
	start := p.input.token(p.cursor).start
	width := p.input.token(end).start - start
	if width > 0 {
		p.builder.unparsed_body(width)
	}
	p.cursor = end
	p.bump()
	p.builder.complete(marker, .block)
	return node.resume(mut p)
}

fn (mut p Parser) operator_name() bool {
	current := p.current()
	overload := match current {
		.plus, .minus, .star, .slash, .percent, .power { true }
		.pipe, .caret, .left_bracket { true }
		.equal, .not_equal, .less, .greater { true }
		.less_equal, .greater_equal { true }
		else { false }
	}
	if !overload { return false }
	p.bump()
	if current != .left_bracket {
		return true
	}
	p.expect(.right_bracket)
	p.take(.assign)
	return true
}

fn (mut p Parser) foreign_name() bool {
	return p.peek() == .dot && p.word(p.cursor) in ['C', 'JS']
}
