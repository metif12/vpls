module parser

import modules.lexer
import modules.syntax { Event }

fn (mut p Parser) type_items(task Task) {
	closing := match task.kind {
		.generic_type { lexer.Kind.right_bracket }
		else { lexer.Kind.right_paren }
	}
	boundary := p.current() == closing || p.declaration_start()
	required := task.kind !in [.parameter_list, .declaration_parameters]
	if boundary && task.step == .type_list && required {
		p.type_expression()
	}
	ended := match p.current() {
		.eof, .right_paren, .right_bracket, .left_brace, .right_brace { true }
		.interpolation_end, .string_end, .semicolon, .colon { true }
		else { boundary }
	}
	if ended {
		p.expect(closing)
		p.complete(task.marker, task.kind)
		return
	}
	item := match task.kind {
		.parameter_list, .declaration_parameters { Step.type_parameter }
		.receiver { Step.type_parameter }
		else { Step.type_expression }
	}
	if task.step != .type_separator {
		p.tasks << Task{ ...task, step: .type_separator }
		p.tasks << Task{ step: item, kind: task.kind }
		return
	}
	if task.kind == .receiver {
		p.report(.unexpected_token, .right_paren)
	}
	p.expect(.comma)
	p.tasks << Task{ ...task, step: .type_items }
}

fn (mut p Parser) type_parameter(task Task) {
	if task.kind == .declaration_parameters {
		p.parameter_declaration()
		return
	}
	marker := p.start()
	shared := task.kind == .receiver && p.current() == .kw_shared
	if p.current() == .kw_mut || shared {
		p.bump()
	}
	p.tasks << Task{ step: .parameter_end, marker: marker }
	p.tasks << Task{ step: .type_expression }
}

fn (mut p Parser) parameter_end(marker int) {
	previous := p.events[p.last]
	first := p.events[p.last + 1]
	named := previous.kind == .named_type && first.token == .identifier
	has_type := !p.line_break && p.type_start()
	if !named || !has_type {
		p.complete(marker, .parameter)
		return
	}
	p.events[p.last] = Event{ ...previous, kind: .parameter_name }
	p.tasks << Task{ step: .complete, marker: marker, kind: .parameter }
	p.tasks << Task{ step: .type_expression }
}

fn (mut p Parser) function_result(marker int) {
	finish := Task{ step: .complete, marker: marker, kind: .function_type }
	p.tasks << finish
	if p.line_break || p.declaration_start() {
		return
	}
	if p.type_start() {
		p.tasks << Task{ step: .type_expression }
	}
}
