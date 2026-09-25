module parser

fn (mut p Parser) lifetime() {
	marker := p.start()
	p.bump()
	if p.current() == .identifier {
		p.bump()
	}
	p.complete(marker, .lifetime)
}

fn (mut p Parser) lifetime_end(task Task) {
	p.tasks << Task{ ...task, step: .complete, kind: .lifetime_type }
	if p.type_start() {
		p.tasks << Task{ step: .type_expression, context: task.context }
	}
}
