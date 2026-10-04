module parser

import modules.syntax { Completed, Marker }

fn (mut p Parser) file_items() Dispatch {
	if p.current() == .eof {
		return p.advance()
	}
	return p.then(Parser.file_items_once, p.checkpoint(), Parser.file_next)
}

fn (mut p Parser) file_next(cursor Checkpoint) Dispatch {
	p.progress(cursor)
	return Dispatch{Parser.file_items}
}

fn (mut p Parser) file_items_once() Dispatch {
	current := p.current()
	if current == .semicolon {
		p.bump()
		return p.advance()
	}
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
	marker := p.events.start()
	if current == .dollar {
		if p.peek() in [.kw_if, .kw_for, .kw_match] {
			scope := Scope{ site: .file }
			return p.comptime_start(Scoped{marker, scope})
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
			declaration := Rule[Marker](Parser.file_declaration)
			return p.call(false, Parser.attributes, marker, declaration)
		}
		else { return p.file_declaration(marker) }
	}
}

fn (mut p Parser) file_declaration(marker Marker) Dispatch {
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

fn (mut p Parser) module_declaration(marker Marker) Dispatch {
	p.bump()
	p.module_name()
	return p.statement_end(Node{marker, .module_declaration})
}

fn (mut p Parser) const_declaration(marker Marker) Dispatch {
	p.bump()
	foreign := p.foreign_name()
	name := p.events.start()
	p.expect(.identifier)
	p.type_qualification()
	p.events.complete(name, .declaration_name)
	node := Node{marker, .const_declaration}
	finish := Rule[Node](Parser.statement_end)
	if foreign {
		return p.call(TypeMode.normal, Parser.parse_type, node, finish)
	}
	p.expect(.assign)
	expr := Expression{ rules: line_expression }
	return p.call(expr, Parser.expression, node, finish)
}

fn (mut p Parser) initializer() Dispatch {
	if p.line_break || p.current() != .assign {
		return p.advance()
	}
	p.bump()
	expr := Expression{ rules: line_expression }
	return p.queue(expr, Parser.expression)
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
	if p.current() == .semicolon {
		p.bump()
	}
	return p.complete(marker, .error)
}

fn (mut p Parser) type_declaration(marker Marker) Dispatch {
	p.bump()
	name := p.events.start()
	p.expect(.identifier)
	p.type_qualification()
	p.events.complete(name, .declaration_name)
	if p.current() == .left_bracket {
		p.name_list(.generic_parameters)
	}
	p.expect(.assign)
	return p.read(TypeMode.normal, Parser.parse_type, marker, Parser.alias_value)
}

fn (mut p Parser) alias_value(marker Marker, left Completed) Dispatch {
	if p.current() != .pipe {
		return p.statement_end(Node{marker, .type_declaration})
	}
	sum := p.events.precede(left)
	node := Node{marker, .type_declaration}
	return p.call(sum, Parser.alias_items, node, Parser.statement_end)
}

fn (mut p Parser) alias_items(marker Marker) Dispatch {
	if p.current() != .pipe {
		return p.complete(marker, .sum_type)
	}
	p.bump()
	next := Rule[Marker](Parser.alias_items)
	return p.call(TypeMode.normal, Parser.parse_type, marker, next)
}

fn (mut p Parser) parameter_declaration() Dispatch {
	marker := p.events.start()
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
	mut name := p.events.start()
	if p.current() == .kw_type {
		p.bump()
	} else {
		p.expect(.identifier)
	}
	for p.current() == .comma {
		p.events.complete(name, .parameter_name)
		p.bump()
		name = p.events.start()
		p.expect(.identifier)
	}
	p.events.complete(name, .parameter_name)
	return p.call(TypeMode.normal, Parser.parse_type, node, Parser.finish)
}
