module parser

fn (mut p Parser) builtin_expression(marker int) {
	current := p.current()
	p.bump()
	typed := p.current() == .left_bracket
	introspection := current in [.kw_sizeof, .kw_typeof, .kw_isreftype]
	if typed && introspection {
		p.bump()
		p.tasks << Task{ step: .builtin_type_end, marker: marker }
		argument := p.start()
		finish := Task{
			step:   .complete
			marker: argument
			kind:   .type_argument
		}
		p.tasks << finish
		p.tasks << Task{ step: .type_expression }
		return
	}
	p.expect(.left_paren)
	if current == .kw_offsetof {
		p.tasks << Task{ step: .offset_field, marker: marker }
		p.tasks << Task{ step: .type_expression }
		return
	}
	p.tasks << Task{ step: .builtin_end, marker: marker }
	unambiguous := p.current() in [
		.left_bracket,
		.question,
		.kw_fn,
		.kw_shared,
		.kw_atomic,
	]
	container := p.current() == .identifier && p.type_head() != .named_type
	if current in [.kw_sizeof, .kw_isreftype] && (unambiguous || container) {
		p.tasks << Task{ step: .type_expression }
		return
	}
	p.tasks << Task{ step: .expression }
}

fn (mut p Parser) builtin_end(task Task) {
	if task.step == .offset_field {
		p.expect(.comma)
		name := p.start()
		if p.current().is_keyword() && !p.declaration_start() {
			p.bump()
		} else {
			p.expect(.identifier)
		}
		p.complete(name, .name)
	}
	if task.step == .builtin_type_end {
		p.expect(.right_bracket)
		if p.current() != .left_paren {
			p.complete(task.marker, .builtin_expression)
			return
		}
		p.bump()
	}
	p.expect(.right_paren)
	p.complete(task.marker, .builtin_expression)
}
