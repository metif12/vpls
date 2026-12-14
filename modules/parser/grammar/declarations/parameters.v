module parser

import modules.syntax { Kind }

fn (mut p Parser) function_parameters(node Node) Dispatch {
	marker := p.builder.start()
	p.expect(.left_paren)
	declared := node.kind in [.function_expression, .function_declaration]
	kind := if declared { Kind.declaration_parameters } else { .parameter_list }
	scope := Scope{ owner: node.kind }
	list := Sequence{ marker: marker, kind: kind, scope: scope }
	return p.then(list, node, Parser.function_return)
}

fn (mut p Parser) generic_parameter() Dispatch {
	if p.current() == .caret {
		p.lifetime()
		return p.advance()
	}
	parameter := Node{p.builder.start(), .generic_parameter}
	p.expect(.identifier)
	if p.line_break || !p.type_start() { return parameter.resume(mut p) }
	return p.wrap(parameter, TypeMode.normal)
}
