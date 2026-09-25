module parser

fn (mut p Parser) aggregate_bases(task Task) {
	p.tasks << Task{ ...task, step: .aggregate_body }
	if !p.token_word(p.cursor, 'implements') {
		return
	}
	if task.kind !in [.struct_declaration, .union_declaration] {
		p.report(.unexpected_token, .left_brace)
	}
	marker := p.start()
	p.bump()
	p.tasks << Task{ step: .implements_items, marker: marker }
}

fn (mut p Parser) implements_items(task Task) {
	if task.step == .implements_separator {
		if p.current() != .comma {
			p.complete(task.marker, .implements_clause)
			return
		}
		p.bump()
	}
	p.tasks << Task{ ...task, step: .implements_separator }
	p.tasks << Task{ step: .type_expression }
}
