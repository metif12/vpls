module parser

fn (mut p Parser) declaration(task Task) {
	match task.step {
		.file_items { p.file_items() }
		.file_declaration { p.file_declaration(task.marker) }
		.function_name { p.function_name(task) }
		.function_generics { p.function_generics(task) }
		.function_parameters { p.function_parameters(task) }
		.function_return { p.function_return(task) }
		.function_body { p.function_body(task) }
		.alias_value, .alias_end { p.alias(task) }
		.import_symbols { p.import_symbols(task.marker) }
		.names_first, .names, .name_separator { p.names(task) }
		.member_declaration { p.member_declaration(task) }
		.global_binding { p.global_binding_at(task.marker) }
		.global_items { p.global_items(task.marker) }
		.attribute_sequence { p.attribute_sequence(task) }
		.attribute_items, .attribute_separator { p.attribute_list(task) }
		.aggregate_body { p.aggregate_body(task) }
		.aggregate_bases { p.aggregate_bases(task) }
		.implements_items, .implements_separator { p.implements_items(task) }
		.member_items { p.member_items(task) }
		.initializer { p.initializer() }
		else {}
	}
}

fn (mut p Parser) file_items() {
	current := p.current()
	if current == .eof {
		return
	}
	p.tasks << Task{ step: .file_items }
	p.file_items_once()
}

fn (mut p Parser) file_items_once() {
	current := p.current()
	if current == .semicolon {
		p.bump()
		return
	}
	script := match current {
		.identifier, .kw_mut, .kw_static { true }
		.kw_if, .kw_for, .kw_return, .kw_assert, .kw_defer { true }
		.kw_unsafe, .kw_asm, .kw_spawn, .kw_go { true }
		.kw_lock, .kw_rlock, .kw_select, .kw_dump { true }
		else { false }
	}
	if script && !(current == .identifier && p.peek() == .identifier) {
		p.statement()
		return
	}
	marker := p.start()
	if current == .dollar {
		if p.peek() in [.kw_if, .kw_for, .kw_match] {
			p.comptime_start(Task{ marker: marker, context: .file })
			return
		}
		finish := Task{
			step:   .statement_end
			marker: marker
			kind:   .expression_statement
		}
		p.tasks << finish
		p.tasks << Task{ step: .expression, context: .line }
		return
	}
	match current {
		.directive {
			p.bump()
			p.complete(marker, .directive)
		}
		.attribute_start {
			p.tasks << Task{ step: .file_declaration, marker: marker }
			p.attribute_sequence(Task{ step: .attribute_sequence })
		}
		else { p.file_declaration(marker) }
	}
}

fn (mut p Parser) file_declaration(marker int) {
	public := p.current() == .kw_pub
	if public {
		p.bump()
	}
	current := p.current()
	if public && current in [.kw_module, .kw_import] {
		p.report(.expected_declaration, .eof)
	}
	if public && current == .directive {
		p.recover_declaration(marker)
		return
	}
	match current {
		.directive {
			p.bump()
			p.complete(marker, .directive)
		}
		.kw_module { p.module_declaration(marker) }
		.kw_const { p.const_declaration(marker) }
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

fn (mut p Parser) module_declaration(marker int) {
	p.bump()
	p.expect(.identifier)
	finish := Task{
		step:   .statement_end
		marker: marker
		kind:   .module_declaration
	}
	p.tasks << finish
}

fn (mut p Parser) const_declaration(marker int) {
	p.bump()
	foreign := p.foreign_name()
	name := p.start()
	p.expect(.identifier)
	p.type_qualification()
	p.complete(name, .declaration_name)
	if foreign {
		finish := Task{
			step:   .statement_end
			marker: marker
			kind:   .const_declaration
		}
		p.tasks << finish
		p.tasks << Task{ step: .type_expression }
		return
	}
	p.expect(.assign)
	finish := Task{
		step:   .statement_end
		marker: marker
		kind:   .const_declaration
	}
	p.tasks << finish
	p.tasks << Task{ step: .expression, context: .line }
}

fn (mut p Parser) initializer() {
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
	mut ended := p.current() in [.eof, .semicolon, .directive]
	for !ended && !p.declaration_start() {
		p.bump()
		ended = p.current() in [.eof, .semicolon, .directive]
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
	if p.current() == .ellipsis {
		marker := p.start()
		p.tasks << Task{ step: .complete, marker: marker, kind: .parameter }
		p.tasks << Task{ step: .type_expression }
		return
	}
	marker := p.start()
	if p.current() in [.kw_mut, .kw_shared, .kw_atomic] {
		p.bump()
	}
	if p.current() == .identifier && p.peek() == .right_paren {
		p.tasks << Task{ step: .complete, marker: marker, kind: .parameter }
		p.tasks << Task{ step: .type_expression }
		return
	}
	mut name := p.start()
	if p.current() == .kw_type {
		p.bump()
	} else {
		p.expect(.identifier)
	}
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
