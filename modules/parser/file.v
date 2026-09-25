module parser

fn (mut p Parser) file_items(_ int, _ Parsed) Parsed {
	if p.current() == .eof {
		return Parsed{}
	}
	return p.call(0, Parser.file_items_once, p.cursor, Parser.file_next)
}

fn (mut p Parser) file_next(cursor int, _ Parsed) Parsed {
	p.progress(cursor)
	return p.tail_call(0, Parser.file_items)
}

fn (mut p Parser) file_items_once(_ int, _ Parsed) Parsed {
	current := p.current()
	if current == .semicolon {
		p.bump()
		return Parsed{}
	}
	script := match current {
		.identifier, .kw_mut, .kw_static { true }
		.kw_if, .kw_for, .kw_return, .kw_assert, .kw_defer { true }
		.kw_unsafe, .kw_asm, .kw_spawn, .kw_go { true }
		.kw_lock, .kw_rlock, .kw_select, .kw_dump { true }
		else { false }
	}
	if script && !(current == .identifier && p.peek() == .identifier) {
		return p.statement(0, Parsed{})
	}
	marker := p.start()
	if current == .dollar {
		if p.peek() in [.kw_if, .kw_for, .kw_match] {
			scope := Scope{ site: .file }
			return p.comptime_start(Scoped{marker, scope}, Parsed{})
		}
		node := Node{marker, .expression_statement}
		expr := Expression{ rules: line_expression }
		return p.call(expr, Parser.expression, node, Parser.statement_end)
	}
	match current {
		.directive {
			p.bump()
			return p.complete(marker, .directive)
		}
		.attribute_start {
			return p.call(false, Parser.attributes, marker, Parser.file_declaration)
		}
		else { return p.file_declaration(marker, Parsed{}) }
	}
}

fn (mut p Parser) file_declaration(marker int, _ Parsed) Parsed {
	public := p.current() == .kw_pub
	if public {
		p.bump()
	}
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

fn (mut p Parser) module_declaration(marker int) Parsed {
	p.bump()
	p.expect(.identifier)
	return p.statement_end(Node{marker, .module_declaration}, Parsed{})
}

fn (mut p Parser) const_declaration(marker int) Parsed {
	p.bump()
	foreign := p.foreign_name()
	name := p.start()
	p.expect(.identifier)
	p.type_qualification()
	p.complete(name, .declaration_name)
	node := Node{marker, .const_declaration}
	if foreign {
		return p.call(TypeMode.normal, Parser.parse_type, node, Parser.statement_end)
	}
	p.expect(.assign)
	expr := Expression{ rules: line_expression }
	return p.call(expr, Parser.expression, node, Parser.statement_end)
}

fn (mut p Parser) initializer(_ int, _ Parsed) Parsed {
	if p.line_break || p.current() != .assign {
		return Parsed{}
	}
	p.bump()
	expr := Expression{ rules: line_expression }
	return p.tail_call(expr, Parser.expression)
}

fn (mut p Parser) recover_declaration(marker int) Parsed {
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
	return p.complete(marker, .error)
}

fn (mut p Parser) type_declaration(marker int) Parsed {
	p.bump()
	name := p.start()
	p.expect(.identifier)
	p.type_qualification()
	p.complete(name, .declaration_name)
	if p.current() == .left_bracket {
		p.name_list(.generic_parameters)
	}
	p.expect(.assign)
	return p.call(TypeMode.normal, Parser.parse_type, marker, Parser.alias_value)
}

fn (mut p Parser) alias_value(marker int, result Parsed) Parsed {
	if p.current() != .pipe {
		return p.statement_end(Node{marker, .type_declaration}, Parsed{})
	}
	if !result.present {
		panic('type alias did not return a node')
	}
	left := result
	sum := p.precede(left)
	node := Node{marker, .type_declaration}
	return p.call(sum, Parser.alias_items, node, Parser.statement_end)
}

fn (mut p Parser) alias_items(marker int, _ Parsed) Parsed {
	if p.current() != .pipe {
		return p.complete(marker, .sum_type)
	}
	p.bump()
	return p.call(TypeMode.normal, Parser.parse_type, marker, Parser.alias_items)
}

fn (mut p Parser) parameter_declaration() Parsed {
	marker := p.start()
	node := Node{marker, .parameter}
	if p.current() == .ellipsis {
		return p.call(TypeMode.normal, Parser.parse_type, node, Parser.finish)
	}
	if p.current() in [.kw_mut, .kw_shared, .kw_atomic] {
		p.bump()
	}
	if p.current() == .identifier && p.peek() == .right_paren {
		return p.call(TypeMode.normal, Parser.parse_type, node, Parser.finish)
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
	return p.call(TypeMode.normal, Parser.parse_type, node, Parser.finish)
}
