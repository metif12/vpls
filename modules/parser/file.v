module parser

fn (mut p Parser) declaration(task Task) {
	match task.step {
		.file_items { p.file_items() }
		.function_name { p.function_name(task) }
		.function_generics { p.function_generics(task) }
		.function_parameters { p.function_parameters(task) }
		.function_return { p.function_return(task) }
		.function_body { p.function_body(task) }
		.alias_value, .alias_end { p.alias(task) }
		.import_symbols { p.import_symbols(task.marker) }
		.names_first, .names, .name_separator { p.names(task) }
		else {}
	}
}

fn (mut p Parser) file_items() {
	if p.current() == .eof {
		return
	}
	p.tasks << Task{ step: .file_items }
	if p.current() == .semicolon {
		p.bump()
		return
	}
	marker := p.start()
	public := p.current() == .kw_pub
	if public {
		p.bump()
	}
	if public {
		match p.current() {
			.kw_fn, .kw_type, .kw_const, .kw_global {}
			.kw_struct, .kw_union, .kw_enum, .kw_interface {}
			else { p.report(.expected_declaration, .eof) }
		}
	}
	finish := Task{ step: .statement_end, marker: marker }
	if p.current() == .kw_module {
		p.bump()
		p.expect(.identifier)
		p.tasks << Task{ ...finish, kind: .module_declaration }
		return
	}
	if p.current() == .kw_const {
		p.bump()
		name := p.start()
		p.expect(.identifier)
		p.complete(name, .declaration_name)
		p.expect(.assign)
		p.tasks << Task{ ...finish, kind: .const_declaration }
		p.tasks << Task{ step: .expression, context: .line }
		return
	}
	if p.current() == .directive {
		p.bump()
		p.complete(marker, .directive)
		return
	}
	match p.current() {
		.kw_import { p.import_declaration(marker) }
		.kw_type { p.type_declaration(marker) }
		.kw_fn { p.function_declaration(marker) }
		.kw_global { p.global_declaration(marker) }
		.kw_struct, .kw_union, .kw_enum, .kw_interface {
			p.aggregate_declaration(marker)
		}
		else { p.recover_declaration(marker) }
	}
}

fn (mut p Parser) initializer(task Task) {
	p.tasks << Task{ ...task, step: .statement_end }
	if p.line_break || p.current() != .assign {
		return
	}
	p.bump()
	p.tasks << Task{ step: .expression, context: .line }
}

fn (mut p Parser) recover_declaration(marker int) {
	p.report(.expected_declaration, .eof)
	if p.current() != .eof {
		p.bump()
	}
	mut boundary := p.current() in [.eof, .semicolon] || p.declaration_start()
	for !boundary {
		p.bump()
		boundary = p.current() in [.eof, .semicolon] || p.declaration_start()
	}
	if p.current() == .semicolon {
		p.bump()
	}
	p.complete(marker, .error)
}

fn (mut p Parser) type_declaration(marker int) {
	p.bump()
	name := p.start()
	p.expect(.identifier)
	p.type_qualification()
	p.complete(name, .declaration_name)
	p.tasks << Task{ step: .alias_value, marker: marker }
	if p.current() == .left_bracket {
		p.name_list(.generic_parameters)
	}
}

fn (mut p Parser) alias(task Task) {
	if task.step == .alias_value {
		p.expect(.assign)
		p.tasks << Task{ ...task, step: .alias_end }
		p.tasks << Task{ step: .type_expression }
		return
	}
	if p.current() != .pipe && task.kind == .sum_type {
		p.complete(task.marker, .sum_type)
		return
	}
	if p.current() != .pipe {
		p.separator()
		p.complete(task.marker, .type_declaration)
		return
	}
	finish := Task{
		step:   .statement_end
		marker: task.marker
		kind:   .type_declaration
	}
	mut continuation := task
	if task.kind != .sum_type {
		p.tasks << finish
		continuation = Task{ ...task, marker: p.precede(), kind: .sum_type }
	}
	p.bump()
	p.tasks << continuation
	p.tasks << Task{ step: .type_expression }
}

fn (mut p Parser) parameter_declaration() {
	marker := p.start()
	if p.current() in [.kw_mut, .kw_shared, .kw_atomic] {
		p.bump()
	}
	mut name := p.start()
	p.expect(.identifier)
	for p.current() == .comma {
		p.complete(name, .parameter_name)
		p.bump()
		name = p.start()
		p.expect(.identifier)
	}
	p.complete(name, .parameter_name)
	p.tasks << Task{ step: .complete, marker: marker, kind: .parameter }
	p.tasks << Task{ step: .type_expression }
}
