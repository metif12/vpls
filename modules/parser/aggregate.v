module parser

import modules.syntax { Kind }

fn (mut p Parser) aggregate_declaration(marker int) {
	mut kind := match p.current() {
		.kw_struct { Kind.struct_declaration }
		.kw_union { Kind.union_declaration }
		.kw_enum { Kind.enum_declaration }
		else { Kind.interface_declaration }
	}
	p.bump()
	if p.foreign_name() {
		kind = match kind {
			.struct_declaration { Kind.foreign_struct }
			.union_declaration { Kind.foreign_union }
			else { kind }
		}
	}
	name := p.start()
	p.expect(.identifier)
	p.type_qualification()
	p.complete(name, .declaration_name)
	p.tasks << Task{ step: .aggregate_body, marker: marker, kind: kind }
	if kind == .enum_declaration && p.current() == .kw_as {
		p.bump()
		p.tasks << Task{ step: .type_expression }
		return
	}
	if kind != .enum_declaration && p.current() == .left_bracket {
		p.name_list(.generic_parameters)
	}
}

fn (mut p Parser) aggregate_body(task Task) {
	if p.current() != .left_brace {
		if task.kind !in [.foreign_struct, .foreign_union] {
			p.expect(.left_brace)
		}
		p.complete(task.marker, task.kind)
		return
	}
	p.tasks << Task{ ...task, step: .complete }
	marker := p.start()
	p.bump()
	p.tasks << Task{ step: .member_items, marker: marker, kind: task.kind }
}

fn (mut p Parser) member_items(task Task) {
	if task.kind != .enum_declaration && p.member_section() {
		p.tasks << task
		return
	}
	closing := p.current() in [.right_brace, .eof]
	if closing || p.declaration_start() {
		p.expect(.right_brace)
		p.complete(task.marker, .member_list)
		return
	}
	p.tasks << task
	if p.current() == .semicolon {
		p.bump()
		return
	}
	marker := p.start()
	word := p.current() == .identifier || p.current().is_keyword()
	if !word {
		p.report(.unexpected_token, .identifier)
		p.bump()
		p.complete(marker, .error)
		return
	}
	if task.kind == .enum_declaration {
		name := p.start()
		p.bump()
		p.complete(name, .declaration_name)
		variant := Task{ marker: marker, kind: .enum_variant }
		p.member_value(variant)
		return
	}
	p.field_declaration(marker, task.kind)
}

fn (mut p Parser) member_section() bool {
	match p.current() {
		.kw_pub, .kw_mut, .kw_global, .kw_module {}
		else { return false }
	}
	next := p.peek()
	combined := p.current() == .kw_pub && next == .kw_mut
	if next != .colon && !combined {
		return false
	}
	marker := p.start()
	p.bump()
	if combined {
		p.bump()
	}
	p.expect(.colon)
	p.complete(marker, .member_section)
	return true
}

fn (mut p Parser) field_declaration(marker int, owner Kind) {
	next := p.peek()
	token := p.input.token(p.cursor)
	first := p.input.source[token.start]
	generic := next == .left_bracket && first >= `A` && first <= `Z`
	if next == .dot || generic {
		finish := Task{
			step:   .statement_end
			marker: marker
			kind:   .embedded_type
		}
		p.tasks << finish
		p.tasks << Task{ step: .type_expression }
		return
	}
	mut name := p.start()
	p.bump()
	ended := p.line_break || p.current() in [.right_brace, .semicolon, .eof]
	if ended {
		p.complete(name, .named_type)
		p.separator()
		p.complete(marker, .embedded_type)
		return
	}
	p.complete(name, .declaration_name)
	if owner == .interface_declaration && p.current() == .left_paren {
		method := Task{
			step:   .function_parameters
			marker: marker
			kind:   .interface_method
		}
		p.tasks << method
		return
	}
	for p.current() == .comma {
		p.bump()
		name = p.start()
		p.expect(.identifier)
		p.complete(name, .declaration_name)
	}
	value := Task{
		step:   .member_value
		marker: marker
		kind:   .field_declaration
	}
	p.tasks << value
	p.tasks << Task{ step: .type_expression }
}

fn (mut p Parser) member_value(task Task) {
	p.tasks << Task{ ...task, step: .statement_end }
	if p.line_break || p.current() != .assign {
		return
	}
	p.bump()
	p.tasks << Task{ step: .expression, context: .line }
}
