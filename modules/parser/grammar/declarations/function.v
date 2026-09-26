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

fn (mut p Parser) function_expression(marker Marker) Dispatch {
	node := Node{marker, .function_expression}
	if p.current() == .left_bracket {
		p.name_list(.closure_bindings)
	}
	return p.function_generics(node)
}

fn (mut p Parser) function_generics(node Node) Dispatch {
	if p.current() == .left_bracket {
		p.name_list(.generic_parameters)
	}
	return p.function_parameters(node)
}

fn (mut p Parser) function_parameters(node Node) Dispatch {
	marker := p.events.start()
	p.expect(.left_paren)
	kind := if node.kind in [.foreign_function, .interface_method] {
		Kind.parameter_list
	} else {
		Kind.declaration_parameters
	}
	parameters := match node.kind {
		.foreign_function, .interface_method, .function_expression {
			ParameterNames.optional_names
		}
		else { ParameterNames.named }
	}
	list := TypeList{ node: Node{marker, kind}, parameters: parameters }
	return p.call(list, Parser.type_list, node, Parser.function_return)
}

fn (mut p Parser) function_return(node Node) Dispatch {
	returns := !p.line_break && !p.declaration_start() && p.type_start()
	if node.kind == .function_type {
		if returns {
			return p.call(TypeMode.normal, Parser.parse_type, node, Parser.finish)
		}
		return p.complete(node.marker, node.kind)
	}
	if returns {
		return p.call(TypeMode.normal, Parser.parse_type,
			node, Parser.function_body)
	}
	return p.function_body(node)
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
