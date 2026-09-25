module parser

import modules.syntax { Kind }
import modules.lexer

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
	p.tasks << Task{ step: .aggregate_bases, marker: marker, kind: kind }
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
		finish := Task{
			step:   .statement_end
			marker: marker
			kind:   .enum_variant
		}
		p.tasks << finish
		p.tasks << Task{ step: .attribute_sequence, context: .line }
		p.initializer()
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
	module_mut := next == .identifier && p.token_word(p.next, 'module_mut')
	combined := p.current() == .kw_pub && (next == .kw_mut || module_mut)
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
	finish := Task{ step: .statement_end, marker: marker, kind: .embedded_type }
	attributes := Task{ step: .attribute_sequence, context: .line }
	qualifier := p.current() == .kw_volatile && p.peek() == .identifier
	following := if qualifier {
		p.next_on_line(p.next) or { lexer.Kind.eof }
	} else {
		lexer.Kind.eof
	}
	match following {
		.eof, .semicolon, .right_brace, .assign, .attribute_start {}
		else { p.bump() }
	}
	next := p.peek()
	token := p.input.token(p.cursor)
	first := p.input.source[token.start]
	generic := next == .left_bracket && first >= `A` && first <= `Z`
	if next == .dot || generic {
		p.tasks << finish
		p.tasks << attributes
		p.tasks << Task{ step: .type_expression }
		return
	}
	mut name := p.start()
	p.bump()
	ended := match p.current() {
		.right_brace, .semicolon, .eof, .attribute_start { true }
		else { p.line_break }
	}
	if ended {
		p.complete(name, .named_type)
		p.tasks << finish
		p.tasks << attributes
		return
	}
	p.complete(name, .declaration_name)
	method_start := p.current() in [.left_paren, .left_bracket]
	if owner == .interface_declaration && method_start {
		method := Task{
			step:   .function_parameters
			marker: marker
			kind:   .interface_method
		}
		p.function_generics(method)
		return
	}
	for p.current() == .comma {
		p.bump()
		name = p.start()
		p.expect(.identifier)
		p.complete(name, .declaration_name)
	}
	p.tasks << Task{ ...finish, kind: .field_declaration }
	p.tasks << attributes
	p.tasks << Task{ step: .initializer }
	p.tasks << Task{ step: .type_expression }
}
