module parser

import modules.lexer
import modules.syntax { Kind }

fn (mut p Parser) import_declaration(marker int) {
	p.bump()
	finish := Task{
		step:   .statement_end
		marker: marker
		kind:   .import_declaration
	}
	p.tasks << finish
	p.import_spec()
}

fn (mut p Parser) import_spec() {
	marker := p.start()
	if p.current() != .identifier {
		if p.current() == .eof || p.declaration_start() {
			p.expect(.identifier)
		} else {
			p.report(.unexpected_token, .identifier)
			p.bump()
		}
		p.complete(marker, .error)
		return
	}
	p.bump()
	p.type_qualification()
	if p.current() == .kw_as {
		alias := p.start()
		p.bump()
		p.expect(.identifier)
		p.complete(alias, .import_alias)
	}
	finish := Task{ step: .complete, marker: marker, kind: .import_spec }
	p.tasks << finish
	if p.current() == .left_brace {
		p.name_list(.import_symbols)
	}
}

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
	if p.current() == closing {
		if task.step == .names_first {
			p.expect(.identifier)
		}
		p.bump()
		p.complete(task.marker, task.kind)
		return
	}
	boundary := match p.current() {
		.eof, .left_paren, .right_paren, .left_brace,
		.right_brace, .right_bracket {
			true
		}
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
	if p.current() == .identifier {
		p.bump()
	} else {
		p.report(.unexpected_token, .identifier)
		p.bump()
	}
	p.tasks << Task{ ...task, step: .name_separator }
}

fn (mut p Parser) import_symbols(marker int) {
	closing := p.current() in [.right_brace, .eof]
	boundary := p.line_break && p.declaration_start()
	if closing || (boundary && p.peek() == .identifier) {
		p.expect(.right_brace)
		p.complete(marker, .import_symbols)
		return
	}
	word := p.current() == .identifier || p.current().is_keyword()
	if !word {
		p.report(.unexpected_token, .identifier)
	}
	p.bump()
	if word && p.current() == .comma {
		p.bump()
	}
	p.tasks << Task{ step: .import_symbols, marker: marker }
}
