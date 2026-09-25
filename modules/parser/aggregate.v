module parser

import modules.syntax { Kind }
import modules.lexer

fn (mut p Parser) aggregate_declaration(marker int) Parsed {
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
	node := Node{marker, kind}
	if kind == .enum_declaration && p.current() == .kw_as {
		p.bump()
		mode := TypeMode.normal
		return p.call(mode, Parser.parse_type, node, Parser.aggregate_bases)
	}
	if kind != .enum_declaration && p.current() == .left_bracket {
		p.name_list(.generic_parameters)
	}
	return p.aggregate_bases(node, Parsed{})
}

fn (mut p Parser) aggregate_body(node Node, _ Parsed) Parsed {
	if p.current() != .left_brace {
		if node.kind !in [.foreign_struct, .foreign_union] {
			p.expect(.left_brace)
		}
		return p.complete(node.marker, node.kind)
	}
	marker := p.start()
	p.bump()
	members := Node{marker, node.kind}
	return p.call(members, Parser.member_items, node, Parser.finish)
}

fn (mut p Parser) member_items(node Node, _ Parsed) Parsed {
	if node.kind != .enum_declaration && p.member_section() {
		return p.tail_call(node, Parser.member_items)
	}
	closing := p.current() in [.right_brace, .eof] || p.outer_attributes()
	if closing || p.member_boundary(node.kind) {
		p.expect(.right_brace)
		return p.complete(node.marker, .member_list)
	}
	sequence := Sequence[Node]{node, p.cursor}
	scope := Scope{.member, node.kind}
	return p.call(scope, Parser.member_items_once, sequence, Parser.member_next)
}

fn (mut p Parser) member_next(list Sequence[Node], _ Parsed) Parsed {
	closing := p.current() in [.right_brace, .eof] || p.outer_attributes()
	if !closing && !p.member_boundary(list.state.kind) {
		p.progress(list.cursor)
	}
	return p.tail_call(list.state, Parser.member_items)
}

fn (mut p Parser) member_items_once(scope Scope, _ Parsed) Parsed {
	if p.current() == .dollar {
		return p.comptime_start(Scoped{p.start(), scope}, Parsed{})
	}
	if p.member_section() {
		return Parsed{}
	}
	if p.current() == .semicolon {
		p.bump()
		return Parsed{}
	}
	node := Node{p.start(), scope.owner}
	return p.call(false, Parser.attributes, node, Parser.member_declaration)
}

fn (mut p Parser) member_declaration(node Node, _ Parsed) Parsed {
	word := p.current() == .identifier || p.current().is_keyword()
	if !word {
		p.report(.unexpected_token, .identifier)
		p.bump()
		return p.complete(node.marker, .error)
	}
	if node.kind == .enum_declaration {
		name := p.start()
		p.bump()
		p.complete(name, .declaration_name)
		variant := Node{node.marker, .enum_variant}
		return p.call(0, Parser.initializer, variant, Parser.member_attributes)
	}
	return p.field_declaration(node.marker, node.kind)
}

fn (mut p Parser) member_attributes(node Node, _ Parsed) Parsed {
	return p.call(true, Parser.attributes, node, Parser.finish)
}

fn (mut p Parser) field_initializer(node Node, _ Parsed) Parsed {
	return p.call(0, Parser.initializer, node, Parser.member_attributes)
}

fn (mut p Parser) field_declaration(marker int, owner Kind) Parsed {
	embedded := Node{marker, .embedded_type}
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
	mut generic := next == .left_bracket && !p.bracket_type_at(p.next)
	if generic && owner == .interface_declaration {
		end := p.bracket_end(p.next)
		generic = p.input.kinds[p.significant_after(end)] != .left_paren
	}
	if next == .dot || generic {
		return p.call(TypeMode.normal, Parser.parse_type,
			embedded, Parser.member_attributes)
	}
	mut name := p.start()
	p.bump()
	ended := match p.current() {
		.right_brace, .semicolon, .eof, .attribute_start { true }
		else { p.line_break }
	}
	if ended {
		p.complete(name, .named_type)
		return p.member_attributes(embedded, Parsed{})
	}
	p.complete(name, .declaration_name)
	method_start := p.current() == .left_paren
		|| (p.current() == .left_bracket && p.peek() != .right_bracket)
	if owner == .interface_declaration && method_start {
		return p.function_generics(Node{marker, .interface_method}, Parsed{})
	}
	for p.current() == .comma {
		p.bump()
		name = p.start()
		p.expect(.identifier)
		p.complete(name, .declaration_name)
	}
	node := Node{marker, .field_declaration}
	mode := TypeMode.normal
	return p.call(mode, Parser.parse_type, node, Parser.field_initializer)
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

fn (mut p Parser) member_boundary(owner Kind) bool {
	current := p.current()
	if current in [.attribute_start, .kw_type, .kw_module, .kw_const] {
		return false
	}
	if !current.is_keyword() {
		return p.declaration_start()
	}
	named := p.peek() == .identifier
	if !named && owner != .enum_declaration {
		return p.declaration_start()
	}
	index := if named { p.next } else { p.cursor }
	after := p.next_on_line(index) or { lexer.Kind.eof }
	return match after {
		.eof, .assign, .attribute_start, .semicolon, .right_brace { false }
		else { p.declaration_start() }
	}
}
