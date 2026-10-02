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
	expr := Expression{ rules: head_expression }
	if p.current() == .kw_match {
		node := Node{scoped.marker, .comptime_expression}
		return p.call(scoped.scope, Parser.comptime_match, node, Parser.finish)
	}
	if p.current() == .kw_if {
		p.bump()
		return p.call(expr, Parser.expression, scoped, Parser.comptime_if_body)
	}
	if p.current() == .kw_for {
		p.bump()
		first := p.events.start()
		p.expect(.identifier)
		p.events.complete(first, .parameter_name)
		if p.current() == .comma {
			p.bump()
			second := p.events.start()
			p.expect(.identifier)
			p.events.complete(second, .parameter_name)
		}
		p.expect(.kw_in)
		return p.call(expr, Parser.expression, scoped, Parser.comptime_for_body)
	}
	if p.current() == .identifier || p.current().is_keyword() {
		p.bump()
	} else {
		p.expect(.identifier)
	}
	return p.complete(scoped.marker, .comptime_expression)
}

fn (mut p Parser) comptime_match(scope Scope) Dispatch {
	marker := p.events.start()
	p.bump()
	expr := Expression{ rules: head_expression }
	scoped := Scoped{marker, scope}
	return p.call(expr, Parser.expression, scoped, Parser.match_body)
}

fn (mut p Parser) comptime_if_body(arm Scoped) Dispatch {
	return p.call(arm.scope, Parser.comptime_body, arm, Parser.comptime_else)
}

fn (mut p Parser) comptime_for_body(scoped Scoped) Dispatch {
	node := Node{scoped.marker, .comptime_for}
	return p.call(scoped.scope, Parser.comptime_body, node, Parser.finish)
}

fn (mut p Parser) comptime_body(scope Scope) Dispatch {
	marker := p.events.start()
	if p.current() != .left_brace {
		p.expect(.left_brace)
		return p.complete(marker, .comptime_block)
	}
	p.bump()
	return p.queue(Scoped{marker, scope}, Parser.comptime_items)
}

fn (mut p Parser) comptime_items(scoped Scoped) Dispatch {
	if p.comptime_boundary(scoped.scope) {
		p.expect(.right_brace)
		return p.complete(scoped.marker, .comptime_block)
	}
	p.repeat(scoped, Parser.comptime_next)
	return p.queue(scoped.scope, Parser.scoped_item)
}

fn (mut p Parser) scoped_item(scope Scope) Dispatch {
	if p.current() == .dollar && p.peek() in [.kw_if, .kw_for, .kw_match] {
		return p.comptime_start(Scoped{p.events.start(), scope})
	}
	match scope.site {
		.file { return p.file_items_once() }
		.member { return p.member_items_once(scope) }
		.block { return p.statement() }
	}
}

fn (mut p Parser) comptime_else(scoped Scoped) Dispatch {
	if p.current() == .dollar && p.peek() == .kw_else {
		p.bump()
	}
	if p.current() != .kw_else {
		return p.complete(scoped.marker, .comptime_if)
	}
	p.bump()
	node := Node{scoped.marker, .comptime_if}
	if p.current() == .dollar {
		nested := Scoped{p.events.start(), scoped.scope}
		return p.call(nested, Parser.comptime_start, node, Parser.finish)
	}
	return p.call(scoped.scope, Parser.comptime_body, node, Parser.finish)
}

fn (mut p Parser) comptime_boundary(scope Scope) bool {
	if scope.site == .block && p.block_boundary() {
		return true
	}
	return p.current() in [.right_brace, .eof, .kw_else]
}

fn (mut p Parser) comptime_next(list Scoped, checkpoint Checkpoint) Dispatch {
	if !p.comptime_boundary(list.scope) {
		p.progress(checkpoint)
	}
	return p.queue(list, Parser.comptime_items)
}
