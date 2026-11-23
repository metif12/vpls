module parser

import modules.lexer
import modules.syntax { Kind, Marker }

enum MemberForm as u8 {
	field
	embedded
	method
}

fn (mut p Parser) aggregate_declaration(marker Marker) Dispatch {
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
	p.declaration_name()
	node := Node{marker, kind}
	if kind == .enum_declaration && p.current() == .kw_as {
		p.bump()
		return p.then(TypeMode.normal, node, Parser.aggregate_bases)
	}
	if kind != .enum_declaration && p.current() == .left_bracket {
		entry := Entry{Parser.generic_parameters}
		return p.then(entry, node, Parser.aggregate_bases)
	}
	return p.aggregate_bases(node)
}

fn (mut p Parser) aggregate_body(node Node) Dispatch {
	if p.current() != .left_brace {
		if node.kind !in [.foreign_struct, .foreign_union] {
			p.expect(.left_brace)
		}
		return node.resume(mut p)
	}
	p.pending << node
	return p.braced(.member_list, Scope{.member, node.kind})
}

fn (mut p Parser) member_item(scope Scope) Dispatch {
	if p.current() == .dollar {
		return p.comptime_start(Scoped{p.builder.start(), scope})
	}
	if p.member_section() || p.take(.semicolon) {
		return p.advance()
	}
	node := Node{p.builder.start(), scope.owner}
	return p.then(AttributePlacement.leading, node, Parser.member_declaration)
}

fn (mut p Parser) member_declaration(node Node) Dispatch {
	if node.kind == .enum_declaration || !p.inline_field_access() {
		return p.member_value(node)
	}
	p.bump()
	module_mut := p.word(p.cursor) == 'module_mut'
	if module_mut || (p.current() == .kw_mut && p.inline_field_access()) {
		p.bump()
	}
	return p.then(AttributePlacement.leading, node, Parser.member_value)
}

fn (mut p Parser) member_value(node Node) Dispatch {
	reference := p.current() in [.ampersand, .logical_and]
	if reference && node.kind != .enum_declaration {
		return p.typed_member(Node{node.marker, .embedded_type})
	}
	if !p.current().is_word() {
		p.report(.unexpected_token, .identifier)
		p.bump()
		return p.complete(node.marker, .error)
	}
	if node.kind == .enum_declaration {
		name := p.open()
		p.builder.complete(name, .declaration_name)
		variant := Node{node.marker, .enum_variant}
		p.pending << variant
		return p.wrap(AttributePlacement.trailing, Entry{Parser.initializer})
	}
	return p.field_declaration(node.marker, node.kind)
}

fn (mut p Parser) typed_member(node Node) Dispatch {
	p.pending << node
	p.pending << AttributePlacement.trailing
	p.pending << Entry{Parser.initializer}
	return TypeMode.normal
}

fn (mut p Parser) field_declaration(marker Marker, owner Kind) Dispatch {
	qualifier := p.current() == .kw_volatile && p.peek() == .identifier
	if qualifier {
		following := p.next_on_line(p.next) or { lexer.Kind.eof }
		match following {
			.eof, .semicolon, .right_brace {}
			.assign, .attribute_start {}
			else { p.bump() }
		}
	}
	form := p.member_form(owner)
	if form == .embedded {
		return p.typed_member(Node{marker, .embedded_type})
	}
	mut name := p.builder.start()
	p.bump()
	ended := match p.current() {
		.right_brace, .semicolon, .eof, .attribute_start { true }
		else { p.line_break }
	}
	if ended {
		p.builder.complete(name, .named_type)
		return p.wrap(Node{marker, .embedded_type}, AttributePlacement.trailing)
	}
	p.builder.complete(name, .declaration_name)
	if form == .method {
		method := Node{marker, .interface_method}
		return p.function_generics(method)
	}
	for p.take(.comma) {
		name = p.builder.start()
		p.expect(.identifier)
		p.builder.complete(name, .declaration_name)
	}
	return p.typed_member(Node{marker, .field_declaration})
}

fn (mut p Parser) member_form(owner Kind) MemberForm {
	next := p.peek()
	if next in [.dot, .assign] { return .embedded }
	method := owner == .interface_declaration
	if next == .left_paren && method { return .method }
	if next != .left_bracket { return .field }
	end := p.bracket_end(p.next)
	after := p.next_on_line(end) or { lexer.Kind.eof }
	if after == .left_paren && method { return .method }
	if after == .eof || !p.bracket_type_at(p.next) { return .embedded }
	return .field
}

fn (mut p Parser) member_section() bool {
	match p.current() {
		.kw_pub, .kw_mut, .kw_global, .kw_module {}
		else { return false }
	}
	next := p.peek()
	module_mut := p.word(p.next) == 'module_mut'
	combined := p.current() == .kw_pub && (next == .kw_mut || module_mut)
	section := combined && p.input.kinds[p.significant_after(p.next)] == .colon
	if next != .colon && !section {
		return false
	}
	marker := p.open()
	if combined {
		p.bump()
	}
	p.expect(.colon)
	p.builder.complete(marker, .member_section)
	return true
}

fn (mut p Parser) inline_field_access() bool {
	if p.current() !in [.kw_pub, .kw_mut] { return false }
	next := p.peek()
	if next in [.kw_mut, .attribute_start] { return true }
	if !next.is_word() { return false }
	after := p.next_on_line(p.next) or { return false }
	if after == .left_bracket {
		bracket := p.significant_after(p.next)
		return p.word(p.next) != 'map' && p.bracket_type_at(bracket)
	}
	return match after {
		.dot, .assign, .attribute_start { false }
		.eof, .semicolon, .right_brace { false }
		else { true }
	}
}

fn (mut p Parser) member_boundary(owner Kind) bool {
	current := p.current()
	if current in [.attribute_start, .kw_type, .kw_module, .kw_const] {
		return false
	}
	if current == .kw_pub {
		if p.peek() == .attribute_start { return false }
		mut next := p.TokenCursor
		next.cursor = p.next
		return next.declaration_start()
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

fn (mut p Parser) aggregate_bases(node Node) Dispatch {
	if p.word(p.cursor) != 'implements' {
		return p.aggregate_body(node)
	}
	if node.kind !in [.struct_declaration, .union_declaration] {
		p.report(.unexpected_token, .left_brace)
	}
	marker := p.open()
	series := Series{ marker: marker, kind: .implements_clause }
	return p.then(series, node, Parser.aggregate_body)
}
