module parser

import modules.syntax { Marker }
import modules.lexer

struct Delimited {
	marker  Marker @[required]
	closing lexer.Kind
}

fn (mut p Parser) parentheses_end(node Node) Dispatch {
	p.expect(.right_paren)
	return p.complete(node.marker, node.kind)
}

fn (mut p Parser) interpolation_end(marker Marker) Dispatch {
	if p.current() == .colon {
		return p.then(Parser.format_spec, marker, Parser.interpolation_close)
	}
	return p.interpolation_close(marker)
}

fn (mut p Parser) interpolation_close(marker Marker) Dispatch {
	p.expect(.interpolation_end)
	return p.complete(marker, .interpolation)
}

fn (mut p Parser) arguments(marker Marker) Dispatch {
	word := p.current() == .identifier || p.current().is_keyword()
	named := word && p.peek() == .colon
	if p.arguments_end(named) {
		p.expect(.right_paren)
		return p.complete(marker, .call_expression)
	}
	node := Node{marker, .call_expression}
	p.repeat(node, Parser.argument_end)
	return p.queue(named, Parser.argument)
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

fn (mut p Parser) argument_end(list Node, checkpoint Checkpoint) Dispatch {
	word := p.current() == .identifier || p.current().is_keyword()
	named := word && p.peek() == .colon
	if p.arguments_end(named) {
		p.expect(.right_paren)
		return p.complete(list.marker, .call_expression)
	}
	if !p.line_break || !named {
		p.expect(.comma)
	}
	p.progress(checkpoint)
	return p.queue(list.marker, Parser.arguments)
}

fn (mut p Parser) argument(named bool) Dispatch {
	if named {
		marker := p.events.start()
		p.bump()
		p.bump()
		node := Node{marker, .field_initializer}
		return p.call(Expression{}, Parser.expression, node, Parser.finish)
	}
	sharing := p.current() == .kw_shared && p.peek() == .identifier
	if !sharing && p.current() !in [.kw_mut, .ellipsis] {
		return p.queue(Expression{}, Parser.expression)
	}
	marker := p.events.start()
	if p.current() != .ellipsis {
		p.bump()
	}
	if p.current() == .ellipsis {
		p.bump()
	}
	argument := Node{marker, .argument}
	return p.call(Expression{}, Parser.expression, argument, Parser.finish)
}

fn (mut p Parser) index_start(marker Marker) Dispatch {
	if p.current() == .range {
		return p.index_end(marker)
	}
	if p.definite_type() {
		mode := TypeMode.normal
		return p.call(mode, Parser.parse_type, marker, Parser.index_type)
	}
	return p.call(Expression{}, Parser.expression, marker, Parser.index_end)
}

fn (mut p Parser) index_type(marker Marker) Dispatch {
	if p.current() != .left_brace { return p.index_end(marker) }
	body := Node{p.events.start(), .type_expression}
	return p.call(body, Parser.construction, marker, Parser.index_end)
}

fn (mut p Parser) index_end(marker Marker) Dispatch {
	if p.current() == .comma {
		p.bump()
		return p.queue(marker, Parser.index_start)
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
	return p.slice_end(marker)
}

fn (mut p Parser) string_parts(marker Marker) Dispatch {
	if p.current() in [.string_end, .eof] {
		p.expect(.string_end)
		return p.complete(marker, .string_expression)
	}
	if p.current() == .interpolation_start {
		return p.then(Parser.interpolation, marker, Parser.string_parts)
	}
	if p.current() != .string_text {
		p.report(.unexpected_token, .string_end)
	}
	p.bump()
	return p.queue(marker, Parser.string_parts)
}

fn (mut p Parser) interpolation() Dispatch {
	marker := p.events.start()
	p.bump()
	expr := Expression{}
	return p.call(expr, Parser.expression, marker, Parser.interpolation_end)
}

fn (mut p Parser) slice_end(marker Marker) Dispatch {
	if p.current() == .comma {
		p.bump()
		return p.queue(marker, Parser.index_start)
	}
	p.expect(.right_bracket)
	return p.complete(marker, .slice_expression)
}
