module parser

import modules.lexer
import modules.syntax { Kind }

fn (mut p Parser) name_list(kind Kind) {
	marker := p.start()
	p.bump()
	step := match kind {
		.import_symbols { Step.import_symbols }
		else { Step.names_first }
	}
	p.tasks << Task{ step: step, marker: marker, kind: kind }
}

fn (mut p Parser) names(task Task) {
	closing := lexer.Kind.right_bracket
	empty := p.current() == closing && task.step == .names_first
	if empty && task.kind != .closure_bindings {
		p.expect(.identifier)
	}
	boundary := match p.current() {
		.left_paren, .right_paren, .right_bracket { true }
		.left_brace, .right_brace { true }
		.string_end, .interpolation_end { true }
		.eof, .semicolon, .colon, .kw_else, .kw_or { true }
		else { p.declaration_start() }
	}
	if boundary {
		p.expect(closing)
		p.complete(task.marker, task.kind)
		return
	}
	if task.step == .name_separator {
		p.expect(.comma)
		p.tasks << Task{ ...task, step: .names }
		return
	}
	if task.kind == .closure_bindings {
		p.closure_binding()
	} else if p.current() == .caret {
		p.lifetime()
	} else if p.current() == .identifier {
		p.bump()
	} else {
		p.report(.unexpected_token, .identifier)
		p.bump()
	}
	p.tasks << Task{ ...task, step: .name_separator }
}

fn (mut p Parser) closure_binding() {
	marker := p.start()
	cursor := p.cursor
	if p.current() == .kw_mut {
		p.bump()
	}
	shared := p.current() == .kw_shared && p.peek() == .identifier
	if shared || p.current() == .kw_atomic {
		p.bump()
	}
	named := p.current() in [.identifier, .kw_shared]
	if !named {
		p.expect(.identifier)
	}
	if named || p.cursor == cursor {
		p.bump()
	}
	p.complete(marker, .closure_binding)
}
