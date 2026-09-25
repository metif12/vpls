module parser

import modules.syntax
import modules.lexer

struct Delimited {
	marker  int
	closing lexer.Kind
}

fn (mut p Parser) parentheses_end(node Node, _ Parsed) Parsed {
	p.expect(.right_paren)
	return p.complete(node.marker, node.kind)
}

fn (mut p Parser) interpolation_end(marker int, _ Parsed) Parsed {
	if p.current() == .colon {
		return p.call(0, Parser.format_spec, marker, Parser.interpolation_close)
	}
	return p.interpolation_close(marker, Parsed{})
}

fn (mut p Parser) interpolation_close(marker int, _ Parsed) Parsed {
	p.expect(.interpolation_end)
	return p.complete(marker, .interpolation)
}

fn (mut p Parser) arguments(marker int, _ Parsed) Parsed {
	word := p.current() == .identifier || p.current().is_keyword()
	named := word && p.peek() == .colon
	if p.arguments_end(named) {
		p.expect(.right_paren)
		return p.complete(marker, .call_expression)
	}
	node := Node{marker, .call_expression}
	next := Sequence[Node]{node, p.cursor}
	return p.call(named, Parser.argument, next, Parser.argument_end)
}

fn (mut p Parser) arguments_end(named bool) bool {
	if named {
		return false
	}
	return match p.current() {
		.right_paren, .eof, .right_bracket, .right_brace { true }
		.kw_else, .kw_or { true }
		.interpolation_end, .string_end, .semicolon, .colon, .range { true }
		else { p.declaration_start() && p.current() != .kw_type }
	}
}

fn (mut p Parser) argument_end(list Sequence[Node], _ Parsed) Parsed {
	word := p.current() == .identifier || p.current().is_keyword()
	named := word && p.peek() == .colon
	if p.arguments_end(named) {
		p.expect(.right_paren)
		return p.complete(list.state.marker, .call_expression)
	}
	if !p.line_break || !named {
		p.expect(.comma)
	}
	p.progress(list.cursor)
	return p.tail_call(list.state.marker, Parser.arguments)
}

fn (mut p Parser) argument(named bool, _ Parsed) Parsed {
	if named {
		marker := p.start()
		p.bump()
		p.bump()
		node := Node{marker, .field_initializer}
		return p.call(Expression{}, Parser.expression, node, Parser.finish)
	}
	sharing := p.current() == .kw_shared && p.peek() == .identifier
	if !sharing && p.current() !in [.kw_mut, .ellipsis] {
		return p.tail_call(Expression{}, Parser.expression)
	}
	marker := p.start()
	if p.current() != .ellipsis {
		p.bump()
	}
	if p.current() == .ellipsis {
		p.bump()
	}
	return p.call(Expression{}, Parser.expression,
		Node{marker, .argument}, Parser.finish)
}

fn (mut p Parser) index_start(marker int, _ Parsed) Parsed {
	if p.current() == .range {
		return p.index_end(marker, Parsed{})
	}
	if p.definite_type() {
		return p.call(TypeMode.normal, Parser.parse_type, marker, Parser.index_end)
	}
	return p.call(Expression{}, Parser.expression, marker, Parser.index_end)
}

fn (mut p Parser) index_end(marker int, _ Parsed) Parsed {
	if p.current() == .comma {
		p.bump()
		return p.tail_call(marker, Parser.index_start)
	}
	if p.current() != .range {
		p.expect(.right_bracket)
		kind := match p.current() {
			.left_paren, .left_brace { syntax.Kind.bracket_application }
			else { syntax.Kind.index_expression }
		}
		return p.complete(marker, kind)
	}
	p.bump()
	if p.current() !in [.right_bracket, .comma] {
		return p.call(Expression{}, Parser.expression, marker, Parser.slice_end)
	}
	return p.slice_end(marker, Parsed{})
}

fn (mut p Parser) string_parts(marker int, _ Parsed) Parsed {
	if p.current() in [.string_end, .eof] {
		p.expect(.string_end)
		return p.complete(marker, .string_expression)
	}
	if p.current() == .interpolation_start {
		return p.call(0, Parser.interpolation, marker, Parser.string_parts)
	}
	if p.current() != .string_text {
		p.report(.unexpected_token, .string_end)
	}
	p.bump()
	return p.tail_call(marker, Parser.string_parts)
}

fn (mut p Parser) interpolation(_ int, _ Parsed) Parsed {
	marker := p.start()
	p.bump()
	expr := Expression{}
	return p.call(expr, Parser.expression, marker, Parser.interpolation_end)
}

fn (mut p Parser) slice_end(marker int, _ Parsed) Parsed {
	if p.current() == .comma {
		p.bump()
		return p.tail_call(marker, Parser.index_start)
	}
	p.expect(.right_bracket)
	return p.complete(marker, .slice_expression)
}
