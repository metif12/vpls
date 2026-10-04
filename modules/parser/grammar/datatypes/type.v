module parser

import modules.syntax { Marker, Kind }
import modules.lexer

struct TypeOperand {
	node Node
	mode TypeMode
}

enum TypeMode as u8 {
	normal
	literal
}

fn (mut p Parser) parse_type(mode TypeMode) Dispatch {
	marker := p.events.start()
	if p.current() == .caret {
		p.lifetime()
		node := Node{marker, .lifetime_type}
		if p.type_start() {
			return p.call(mode, Parser.parse_type, node, Parser.finish)
		}
		return p.complete(marker, node.kind)
	}
	if p.current() in [.kw_struct, .kw_union] && p.peek() == .left_brace {
		kind := match p.current() {
			.kw_struct { Kind.struct_type }
			else { Kind.union_type }
		}
		p.bump()
		return p.aggregate_body(Node{marker, kind})
	}
	if p.declaration_start() {
		p.report(.expected_type, .eof)
		return p.complete(marker, .missing)
	}
	if p.current() == .dollar {
		p.bump()
		if p.current().is_keyword() || p.current() == .identifier {
			p.bump()
		} else {
			p.expect(.identifier)
		}
		return p.complete(marker, .named_type)
	}
	if p.current() == .identifier {
		return p.type_name(marker, mode)
	}
	kind := match p.current() {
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
		.eof, .comma, .semicolon, .colon, .kw_else { Kind.missing }
		.right_paren, .right_bracket { Kind.missing }
		.left_brace, .right_brace { Kind.missing }
		.interpolation_end, .string_end { Kind.missing }
		else { Kind.error }
	}
	if kind in [.missing, .error] {
		p.report(.expected_type, .eof)
	}
	if kind == .missing {
		return p.complete(marker, kind)
	}
	if kind in [.named_type, .error] {
		p.bump()
		return p.complete(marker, kind)
	}
	if kind == .array_type {
		return p.type_array(marker, mode)
	}
	if kind in [.parenthesized_type, .function_type, .typeof_type] {
		return p.type_parentheses(marker, kind)
	}
	return p.type_prefix(Node{marker, kind}, mode)
}

fn (mut p Parser) type_array(marker Marker, mode TypeMode) Dispatch {
	p.bump()
	if p.current() == .right_bracket {
		return p.type_prefix(Node{marker, .array_type}, mode)
	}
	operand := TypeOperand{Node{marker, .fixed_array_type}, mode}
	if p.current() == .range {
		p.bump()
		return p.type_element(operand)
	}
	return p.call(Expression{}, Parser.expression, operand, Parser.type_element)
}

fn (mut p Parser) type_parentheses(marker Marker, kind Kind) Dispatch {
	if kind == .typeof_type {
		p.bump()
		p.expect(.left_paren)
		finish := Rule[Marker](Parser.typeof_end)
		return p.call(Expression{}, Parser.expression, marker, finish)
	}
	mut list_marker := marker
	mut list_kind := kind
	if kind == .function_type {
		p.bump()
		list_marker = p.events.start()
		list_kind = .parameter_list
	}
	p.expect(.left_paren)
	list_node := Node{list_marker, list_kind}
	list := TypeList{ node: list_node, parameters: .optional_names }
	if kind == .function_type {
		node := Node{marker, kind}
		return p.call(list, Parser.type_list, node, Parser.function_return)
	}
	return p.queue(list, Parser.type_list)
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
		return p.finish(node)
	}
	return p.call(mode, Parser.parse_type, node, Parser.finish)
}

fn (mut p Parser) type_name(marker Marker, mode TypeMode) Dispatch {
	kind := p.type_head()
	if kind in [.channel_type, .thread_type] {
		return p.type_prefix(Node{marker, kind}, mode)
	}
	p.bump()
	if kind == .map_type && p.current() != .left_bracket {
		return p.complete(marker, .named_type)
	}
	if kind == .map_type {
		p.expect(.left_bracket)
		operand := TypeOperand{Node{marker, .map_type}, .normal}
		key_mode := TypeMode.normal
		return p.call(key_mode, Parser.parse_type, operand, Parser.type_element)
	}
	name := match p.current() {
		.dot { Kind.qualified_type }
		else { Kind.named_type }
	}
	p.type_qualification()
	left := p.events.complete(marker, name)
	if p.current() != .left_bracket {
		return p.emit(left)
	}
	if mode == .literal && !p.generic_before_literal() {
		return p.emit(left)
	}
	generic := p.events.precede(left)
	p.bump()
	generic_node := Node{generic, .generic_type}
	list := TypeList{ node: generic_node, parameters: .optional_names }
	return p.queue(list, Parser.type_list)
}

fn (mut p Parser) type_element(operand TypeOperand) Dispatch {
	p.expect(.right_bracket)
	return p.call(operand.mode, Parser.parse_type, operand.node, Parser.finish)
}

fn (p &Parser) type_head() Kind {
	token := p.input.token(p.cursor)
	word := unsafe { p.input.source.substr_unsafe(token.start, token.end) }
	return match word {
		'map' { Kind.map_type }
		'chan' { Kind.channel_type }
		'thread' { Kind.thread_type }
		else { Kind.named_type }
	}
}

fn (mut p Parser) type_qualification() {
	for p.current() == .dot {
		p.bump()
		kind := p.current()
		expected := if kind.is_keyword() { kind } else { lexer.Kind.identifier }
		p.expect(expected)
	}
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
