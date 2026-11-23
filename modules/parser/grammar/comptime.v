module parser

import modules.syntax { Marker }

struct Scoped {
	marker Marker @[required]
	scope  Scope
}

enum Site as u8 {
	block
	file
	member
}

struct Scope {
	site  Site
	owner syntax.Kind
}

fn (mut p Parser) comptime_start(scoped Scoped) Dispatch {
	p.expect(.dollar)
	if p.current() == .kw_match {
		node := Node{scoped.marker, .comptime_expression}
		p.pending << node
		match_head := Scoped{p.open(), scoped.scope}
		return p.then(head_expr, match_head, Parser.match_body)
	}
	if p.take(.kw_if) {
		p.wait(scoped, Parser.comptime_else)
		return p.then(head_expr, scoped.scope, Parser.comptime_body)
	}
	if p.take(.kw_for) {
		first := p.builder.start()
		p.expect(.identifier)
		p.builder.complete(first, .parameter_name)
		if p.take(.comma) {
			second := p.builder.start()
			p.expect(.identifier)
			p.builder.complete(second, .parameter_name)
		}
		p.expect(.kw_in)
		p.pending << Node{scoped.marker, .comptime_for}
		return p.then(head_expr, scoped.scope, Parser.comptime_body)
	}
	p.expect_word()
	return p.complete(scoped.marker, .comptime_expression)
}

fn (mut p Parser) comptime_body(scope Scope) Dispatch {
	return p.braced(.comptime_block, scope)
}

fn (mut p Parser) scoped_item(scope Scope) Dispatch {
	if p.current() == .dollar && p.peek() in [.kw_if, .kw_for, .kw_match] {
		return p.comptime_start(Scoped{p.builder.start(), scope})
	}
	match scope.site {
		.file { return p.file_item() }
		.member { return p.member_item(scope) }
		.block { return p.statement() }
	}
}

fn (mut p Parser) comptime_else(scoped Scoped) Dispatch {
	if p.current() == .dollar && p.peek() == .kw_else {
		p.bump()
	}
	if !p.take(.kw_else) {
		return p.complete(scoped.marker, .comptime_if)
	}
	p.pending << Node{scoped.marker, .comptime_if}
	if p.current() == .dollar {
		nested := Scoped{p.builder.start(), scoped.scope}
		return Invocation[Scoped]{nested, Parser.comptime_start}
	}
	return p.comptime_body(scoped.scope)
}
