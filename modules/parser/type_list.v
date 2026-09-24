module parser

import modules.lexer
import modules.syntax { Event }

fn (mut p Parser) type_items(task Task) {
	closing := match task.kind {
		.generic_type { lexer.Kind.right_bracket }
		else { lexer.Kind.right_paren }
	}
	if p.current() == closing {
		if task.step == .type_list && task.kind != .parameter_list {
			p.type_expression()
		}
		p.bump()
		p.complete(task.marker, task.kind)
		return
	}
	match p.current() {
		.eof, .right_paren, .right_bracket, .left_brace, .right_brace,
		.interpolation_end, .string_end, .semicolon, .colon {
			p.expect(closing)
			p.complete(task.marker, task.kind)
			return
		}
		else {}
	}
	if task.step == .type_separator {
		p.expect(.comma)
		p.tasks << Task{ ...task, step: .type_items }
		return
	}
	p.tasks << Task{ ...task, step: .type_separator }
	step := match task.kind {
		.parameter_list { Step.type_parameter }
		else { Step.type_expression }
	}
	p.tasks << Task{ step: step }
}

fn (mut p Parser) type_parameter(task Task) {
	if task.step == .type_parameter {
		marker := p.start()
		if p.current() == .kw_mut {
			p.bump()
		}
		p.tasks << Task{ step: .parameter_end, marker: marker }
		p.tasks << Task{ step: .type_expression }
		return
	}
	previous := p.events[p.last]
	first := p.events[p.last + 1]
	named := previous.kind == .named_type && first.token == .identifier
	if !named || !p.type_start() {
		p.complete(task.marker, .parameter)
		return
	}
	p.events[p.last] = Event{ ...previous, kind: .parameter_name }
	finish := Task{ step: .complete, marker: task.marker, kind: .parameter }
	p.tasks << finish
	p.tasks << Task{ step: .type_expression }
}

fn (mut p Parser) function_result(marker int) {
	if !p.type_start() {
		p.complete(marker, .function_type)
		return
	}
	finish := Task{ step: .complete, marker: marker, kind: .function_type }
	p.tasks << finish
	p.tasks << Task{ step: .type_expression }
}
