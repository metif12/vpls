module parser

fn (mut p Parser) comptime_start(task Task) {
	p.expect(.dollar)
	if p.current() == .kw_match {
		p.tasks << Task{ ...task, step: .complete, kind: .comptime_expression }
		marker := p.start()
		p.bump()
		p.tasks << Task{ ...task, step: .match_body, marker: marker }
		p.tasks << Task{ step: .expression, context: .head }
		return
	}
	if p.current() == .kw_if {
		p.bump()
		p.tasks << Task{ ...task, step: .comptime_body }
		p.tasks << Task{ step: .expression, context: .head }
		return
	}
	if p.current() == .kw_for {
		p.bump()
		p.expect(.identifier)
		if p.current() == .comma {
			p.bump()
			p.expect(.identifier)
		}
		p.expect(.kw_in)
		p.tasks << Task{ ...task, step: .complete, kind: .comptime_for }
		p.tasks << Task{ ...task, step: .comptime_body, marker: -1 }
		p.tasks << Task{ step: .expression, context: .head }
		return
	}
	if p.current() == .identifier || p.current().is_keyword() {
		p.bump()
	} else {
		p.expect(.identifier)
	}
	p.complete(task.marker, .comptime_expression)
}

fn (mut p Parser) comptime_parts(task Task) {
	match task.step {
		.comptime_body { p.comptime_body(task) }
		.comptime_else { p.comptime_else(task) }
		.comptime_items { p.comptime_items(task) }
		else {}
	}
}

fn (mut p Parser) comptime_body(task Task) {
	if task.marker >= 0 {
		p.tasks << Task{ ...task, step: .comptime_else }
	}
	marker := p.start()
	if p.current() != .left_brace {
		p.expect(.left_brace)
		p.complete(marker, .comptime_block)
		return
	}
	p.bump()
	p.tasks << Task{ ...task, step: .comptime_items, marker: marker }
}

fn (mut p Parser) comptime_items(task Task) {
	nested_boundary := task.context == .nested && p.block_boundary()
	if nested_boundary || p.current() in [.right_brace, .eof, .kw_else] {
		p.expect(.right_brace)
		p.complete(task.marker, .comptime_block)
		return
	}
	p.tasks << task
	if p.current() == .dollar && p.peek() in [.kw_if, .kw_for, .kw_match] {
		p.comptime_start(Task{ ...task, marker: p.start() })
		return
	}
	match task.context {
		.file { p.file_items_once() }
		.member { p.member_items_once(task.kind) }
		else { p.statement() }
	}
}

fn (mut p Parser) comptime_else(task Task) {
	if p.current() == .dollar && p.peek() == .kw_else {
		p.bump()
	}
	if p.current() != .kw_else {
		p.complete(task.marker, .comptime_if)
		return
	}
	p.bump()
	p.tasks << Task{ ...task, step: .complete, kind: .comptime_if }
	if p.current() == .dollar {
		p.comptime_start(Task{ ...task, marker: p.start() })
		return
	}
	p.comptime_body(Task{ ...task, marker: -1 })
}
