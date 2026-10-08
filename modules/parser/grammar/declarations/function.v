module parser

import modules.syntax { Marker, Kind }

struct Function {
	node     Node
	receiver bool
}

fn (mut p Parser) function_declaration(marker Marker) Dispatch {
	p.bump()
	node := Node{marker, .function_declaration}
	if p.current() != .left_paren {
		return p.function_name(Function{node, false})
	}
	receiver := p.events.start()
	p.bump()
	receiver_node := Node{receiver, .receiver}
	list := TypeList{ node: receiver_node, parameters: .optional_names }
	function := Function{node, true}
	return p.call(list, Parser.type_list, function, Parser.function_name)
}

fn (mut p Parser) function_name(function Function) Dispatch {
	node := function.node
	mut next := node
	if p.foreign_name() {
		next = Node{node.marker, .foreign_function}
	}
	name := p.events.start()
	operator := p.operator_name()
	if operator && !function.receiver {
		p.report(.expected_declaration, .identifier)
	}
	if !operator {
		if p.current().is_keyword() {
			p.bump()
		} else {
			p.expect(.identifier)
		}
		p.type_qualification()
	}
	kind := if operator { Kind.operator_name } else { Kind.declaration_name }
	p.events.complete(name, kind)
	return p.function_generics(next)
}

fn (mut p Parser) function_generics(node Node) Dispatch {
	if p.current() == .left_bracket {
		return p.then(Parser.generic_parameters, node, Parser.function_parameters)
	}
	return p.function_parameters(node)
}

fn (mut p Parser) function_return(node Node) Dispatch {
	returns := !p.line_break && !p.declaration_start() && p.type_start()
	finish := match node.kind {
		.function_type { Rule[Node](Parser.finish) }
		else { Rule[Node](Parser.function_body) }
	}
	if returns {
		mode := TypeMode.normal
		return p.call(mode, Parser.parse_type, node, finish)
	}
	return finish(mut p, node)
}

fn (mut p Parser) function_body(node Node) Dispatch {
	if node.kind == .interface_method {
		return p.call(true, Parser.attributes, node, Parser.statement_end)
	}
	if p.current() == .left_brace {
		return p.then(Parser.block, node, Parser.finish)
	}
	if node.kind == .function_expression {
		p.expect(.left_brace)
	}
	return p.complete(node.marker, node.kind)
}

fn (mut p Parser) operator_name() bool {
	current := p.current()
	match current {
		.plus, .minus {}
		.star, .slash, .percent {}
		.power {}
		.pipe, .caret {}
		.equal, .not_equal {}
		.less, .less_equal {}
		.greater, .greater_equal {}
		.left_bracket {}
		else { return false }
	}
	p.bump()
	if current != .left_bracket {
		return true
	}
	p.expect(.right_bracket)
	if p.current() == .assign {
		p.bump()
	}
	return true
}

fn (mut p Parser) foreign_name() bool {
	if p.current() != .identifier || p.peek() != .dot {
		return false
	}
	token := p.input.token(p.cursor)
	source := p.input.source
	return match token.end - token.start {
		1 { source[token.start] == `C` }
		2 { source[token.start] == `J` && source[token.start + 1] == `S` }
		else { false }
	}
}
