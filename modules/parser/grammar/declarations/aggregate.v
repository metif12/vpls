module parser

import modules.syntax { Marker, Kind }
import modules.lexer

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
	name := p.events.start()
	p.expect(.identifier)
	p.type_qualification()
	p.events.complete(name, .declaration_name)
	node := Node{marker, kind}
	if kind == .enum_declaration && p.current() == .kw_as {
		p.bump()
		mode := TypeMode.normal
		return p.call(mode, Parser.parse_type, node, Parser.aggregate_bases)
	}
	if kind != .enum_declaration && p.current() == .left_bracket {
		return p.then(Parser.generic_parameters, node, Parser.aggregate_bases)
	}
	return p.aggregate_bases(node)
}

fn (mut p Parser) aggregate_body(node Node) Dispatch {
	if p.current() != .left_brace {
		if node.kind !in [.foreign_struct, .foreign_union] {
			p.expect(.left_brace)
		}
		return p.complete(node.marker, node.kind)
	}
	marker := p.events.start()
	p.bump()
	members := Node{marker, node.kind}
	return p.call(members, Parser.member_items, node, Parser.finish)
}

fn (mut p Parser) member_items(node Node) Dispatch {
	if node.kind != .enum_declaration && p.member_section() {
		return p.queue(node, Parser.member_items)
	}
	closing := p.current() in [.right_brace, .eof] || p.outer_attributes()
	if closing || p.member_boundary(node.kind) {
		p.expect(.right_brace)
		return p.complete(node.marker, .member_list)
	}
	p.repeat(node, Parser.member_next)
	scope := Scope{.member, node.kind}
	return p.queue(scope, Parser.member_items_once)
}

fn (mut p Parser) member_next(list Node, checkpoint Checkpoint) Dispatch {
	closing := p.current() in [.right_brace, .eof] || p.outer_attributes()
	if !closing && !p.member_boundary(list.kind) {
		p.progress(checkpoint)
	}
	return p.queue(list, Parser.member_items)
}

fn (mut p Parser) member_items_once(scope Scope) Dispatch {
	if p.current() == .dollar {
		return p.comptime_start(Scoped{p.events.start(), scope})
	}
	if p.member_section() {
		return p.advance()
	}
	if p.current() == .semicolon {
		p.bump()
		return p.advance()
	}
	node := Node{p.events.start(), scope.owner}
	return p.call(false, Parser.attributes, node, Parser.member_declaration)
}

fn (mut p Parser) member_declaration(node Node) Dispatch {
	reference := p.current() in [.ampersand, .logical_and]
	if reference && node.kind != .enum_declaration {
		embedded := Node{node.marker, .embedded_type}
		finish := Rule[Node](Parser.member_attributes)
		return p.call(TypeMode.normal, Parser.parse_type, embedded, finish)
	}
	word := p.current() == .identifier || p.current().is_keyword()
	if !word {
		p.report(.unexpected_token, .identifier)
		p.bump()
		return p.complete(node.marker, .error)
	}
	if node.kind == .enum_declaration {
		name := p.events.start()
		p.bump()
		p.events.complete(name, .declaration_name)
		variant := Node{node.marker, .enum_variant}
		return p.then(Parser.initializer, variant, Parser.member_attributes)
	}
	return p.field_declaration(node.marker, node.kind)
}

fn (mut p Parser) member_attributes(node Node) Dispatch {
	return p.call(true, Parser.attributes, node, Parser.finish)
}

fn (mut p Parser) field_initializer(node Node) Dispatch {
	return p.then(Parser.initializer, node, Parser.member_attributes)
}

fn (mut p Parser) field_declaration(marker Marker, owner Kind) Dispatch {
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
	form := p.member_form(owner)
	if form == .embedded {
		finish := Rule[Node](Parser.member_attributes)
		return p.call(TypeMode.normal, Parser.parse_type, embedded, finish)
	}
	mut name := p.events.start()
	p.bump()
	ended := match p.current() {
		.right_brace, .semicolon, .eof, .attribute_start { true }
		else { p.line_break }
	}
	if ended {
		p.events.complete(name, .named_type)
		return p.member_attributes(embedded)
	}
	p.events.complete(name, .declaration_name)
	if form == .method {
		method := Node{marker, .interface_method}
		return p.function_generics(method)
	}
	for p.current() == .comma {
		p.bump()
		name = p.events.start()
		p.expect(.identifier)
		p.events.complete(name, .declaration_name)
	}
	node := Node{marker, .field_declaration}
	mode := TypeMode.normal
	return p.call(mode, Parser.parse_type, node, Parser.field_initializer)
}

fn (mut p Parser) member_form(owner Kind) MemberForm {
	next := p.peek()
	if next == .dot { return .embedded }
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
	module_mut := next == .identifier && p.token_word(p.next, 'module_mut')
	combined := p.current() == .kw_pub && (next == .kw_mut || module_mut)
	if next != .colon && !combined {
		return false
	}
	marker := p.events.start()
	p.bump()
	if combined {
		p.bump()
	}
	p.expect(.colon)
	p.events.complete(marker, .member_section)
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
