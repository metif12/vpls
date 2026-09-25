module parser

import modules.syntax

fn (mut p Parser) function_declaration(marker int) {
	p.bump()
	name := Task{
		step:   .function_name
		marker: marker
		kind:   .function_declaration
	}
	p.tasks << name
	if p.current() != .left_paren {
		return
	}
	receiver := p.start()
	p.bump()
	p.tasks << Task{ step: .type_list, marker: receiver, kind: .receiver }
}

fn (mut p Parser) function_name(task Task) {
	mut next := task
	if p.foreign_name() {
		next = Task{ ...next, kind: .foreign_function }
	}
	name := p.start()
	p.expect(.identifier)
	p.type_qualification()
	p.complete(name, .declaration_name)
	p.function_generics(next)
}

fn (mut p Parser) function_expression(marker int) {
	next := Task{
		step:   .function_generics
		marker: marker
		kind:   .function_expression
	}
	p.tasks << next
	if p.current() == .left_bracket {
		p.name_list(.closure_bindings)
	}
}

fn (mut p Parser) function_generics(task Task) {
	p.tasks << Task{ ...task, step: .function_parameters }
	if p.current() == .left_bracket {
		p.name_list(.generic_parameters)
	}
}

fn (mut p Parser) function_parameters(task Task) {
	marker := p.start()
	p.expect(.left_paren)
	kind := if task.kind in [.foreign_function, .interface_method] {
		syntax.Kind.parameter_list
	} else {
		syntax.Kind.declaration_parameters
	}
	p.tasks << Task{ ...task, step: .function_return }
	p.tasks << Task{ step: .type_list, marker: marker, kind: kind }
}

fn (mut p Parser) function_return(task Task) {
	step := match task.kind {
		.function_type { Step.complete }
		else { Step.function_body }
	}
	p.tasks << Task{ ...task, step: step }
	if p.line_break || p.declaration_start() {
		return
	}
	if p.type_start() {
		p.tasks << Task{ step: .type_expression }
	}
}

fn (mut p Parser) function_body(task Task) {
	if task.kind == .interface_method {
		p.tasks << Task{ ...task, step: .statement_end }
		p.tasks << Task{ step: .attribute_sequence, context: .line }
		return
	}
	if p.current() == .left_brace {
		p.tasks << Task{ ...task, step: .complete }
		p.block()
		return
	}
	if task.kind != .foreign_function {
		p.expect(.left_brace)
	}
	p.complete(task.marker, task.kind)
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
