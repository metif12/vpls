module parser

import modules.syntax { Marker }

fn (mut p Parser) file_item() Dispatch {
	current := p.current()
	if p.take(.semicolon) { return p.advance() }
	script := match current {
		.identifier, .kw_mut, .kw_static { true }
		.kw_if, .kw_for, .kw_return, .kw_assert, .kw_defer { true }
		.kw_unsafe, .kw_asm, .kw_spawn, .kw_go { true }
		.kw_lock, .kw_rlock, .kw_select, .kw_dump { true }
		else { false }
	}
	if script && !(current == .identifier && p.peek() == .identifier) {
		return p.statement()
	}
	marker := p.builder.start()
	if current == .dollar {
		if p.peek() in [.kw_if, .kw_for, .kw_match] {
			scope := Scope{ site: .file }
			return p.comptime_start(Scoped{marker, scope})
		}
		node := Node{marker, .expression_statement}
		return p.then(line_expr, node, Parser.statement_end)
	}
	if current == .attribute_start {
		declaration := Rule[Marker](Parser.file_declaration)
		return p.then(AttributePlacement.leading, marker, declaration)
	}
	return p.file_declaration(marker)
}

fn (mut p Parser) file_declaration(marker Marker) Dispatch {
	public := p.take(.kw_pub)
	current := p.current()
	if public && current in [.kw_module, .kw_import] {
		p.report(.expected_declaration, .eof)
	}
	if public && current == .directive {
		return p.recover_declaration(marker)
	}
	match current {
		.directive {
			p.bump()
			return p.complete(marker, .directive)
		}
		.kw_module { return p.module_declaration(marker) }
		.kw_const { return p.const_declaration(marker) }
		.kw_import { return p.import_declaration(marker) }
		.kw_type { return p.type_declaration(marker) }
		.kw_fn { return p.function_declaration(marker) }
		.kw_global { return p.global_declaration(marker) }
		.kw_struct, .kw_union, .kw_enum, .kw_interface {
			return p.aggregate_declaration(marker)
		}
		else { return p.recover_declaration(marker) }
	}
}

fn (mut p Parser) module_declaration(marker Marker) Dispatch {
	p.bump()
	p.module_name()
	return p.statement_end(Node{marker, .module_declaration})
}

fn (mut p Parser) declaration_name() {
	name := p.builder.start()
	p.expect(.identifier)
	p.type_qualification()
	p.builder.complete(name, .declaration_name)
}

fn (mut p Parser) const_declaration(marker Marker) Dispatch {
	p.bump()
	foreign := p.foreign_name()
	p.declaration_name()
	node := Node{marker, .const_declaration}
	finish := Rule[Node](Parser.statement_end)
	if foreign {
		return p.then(TypeMode.normal, node, finish)
	}
	p.expect(.assign)
	return p.then(line_expr, node, finish)
}

fn (mut p Parser) initializer() Dispatch {
	if p.line_break || p.current() != .assign {
		return p.advance()
	}
	p.bump()
	return line_expr
}

fn (mut p Parser) recover_declaration(marker Marker) Dispatch {
	p.report(.expected_declaration, .eof)
	if p.current() != .eof {
		p.bump()
	}
	mut ended := p.current() in [.eof, .semicolon, .directive]
	for !ended && !p.declaration_start() {
		p.bump()
		ended = p.current() in [.eof, .semicolon, .directive]
	}
	p.take(.semicolon)
	return p.complete(marker, .error)
}

fn (mut p Parser) type_declaration(marker Marker) Dispatch {
	p.bump()
	p.declaration_name()
	if p.current() == .left_bracket {
		entry := Entry{Parser.generic_parameters}
		return p.then(entry, marker, Parser.type_alias)
	}
	return p.type_alias(marker)
}

fn (mut p Parser) type_alias(marker Marker) Dispatch {
	p.expect(.assign)
	if p.named_sum() {
		p.wait(Node{marker, .sum_declaration}, Parser.statement_end)
		return Series{ marker: p.builder.start(), kind: .named_variants }
	}
	p.wait(Node{marker, .type_declaration}, Parser.statement_end)
	p.pending << Entry{Parser.alias_value}
	return TypeMode.normal
}

fn (p &Parser) named_sum() bool {
	mut slot := p.cursor
	for p.input.kinds[slot] == .identifier {
		next := p.significant_after(slot)
		kind := p.input.kinds[next]
		if kind == .left_paren { return p.next_on_line(slot) != none }
		if kind != .pipe { return false }
		slot = p.significant_after(next)
	}
	return false
}

fn (mut p Parser) sum_variant() Dispatch {
	marker := p.builder.start()
	name := p.builder.start()
	p.expect(.identifier)
	p.builder.complete(name, .declaration_name)
	node := Node{marker, .sum_variant}
	if p.line_break || !p.take(.left_paren) { return node.resume(mut p) }
	return p.then(TypeMode.normal, node, Parser.delimiter_end)
}

fn (mut p Parser) alias_value() Dispatch {
	if p.current() != .pipe { return p.advance() }
	sum := p.builder.precede(p.completed())
	return SeriesTail(Series{ marker: sum, kind: .sum_type }).resume(mut p)
}
