module parser

struct Resume[T] {
	state T
	run   fn (mut Parser, T, Parsed) Parsed @[required]
}

enum Storage as u8 {
	marker
	node
	expression
	values
	statement
	types
	type_mode
	scoped
	scope
	delimited
	sequence
	scoped_sequence
	type_sequence
	type_operand
	flag
}

struct Machine {
mut:
	invoking         bool
	order            []Storage
	markers          []Resume[int]
	nodes            []Resume[Node]
	expressions      []Resume[Expression]
	values           []Resume[Values]
	statements       []Resume[Statement]
	types            []Resume[TypeList]
	modes            []Resume[TypeMode]
	scoped           []Resume[Scoped]
	scopes           []Resume[Scope]
	delimited        []Resume[Delimited]
	sequences        []Resume[Sequence[Node]]
	scoped_sequences []Resume[Sequence[Scoped]]
	type_sequences   []Resume[Sequence[TypeList]]
	operands         []Resume[TypeOperand]
	flags            []Resume[bool]
}

fn (mut m Machine) push[T](state T,
	run fn (mut Parser, T, Parsed) Parsed) {
	frame := Resume[T]{state, run}
	$if T is int {
		m.markers << frame
		m.order << .marker
	} $else $if T is Node {
		m.nodes << frame
		m.order << .node
	} $else $if T is Expression {
		m.expressions << frame
		m.order << .expression
	} $else $if T is Values {
		m.values << frame
		m.order << .values
	} $else $if T is Statement {
		m.statements << frame
		m.order << .statement
	} $else $if T is TypeList {
		m.types << frame
		m.order << .types
	} $else $if T is TypeMode {
		m.modes << frame
		m.order << .type_mode
	} $else $if T is Scoped {
		m.scoped << frame
		m.order << .scoped
	} $else $if T is Scope {
		m.scopes << frame
		m.order << .scope
	} $else $if T is Delimited {
		m.delimited << frame
		m.order << .delimited
	} $else $if T is Sequence[Node] {
		m.sequences << frame
		m.order << .sequence
	} $else $if T is Sequence[Scoped] {
		m.scoped_sequences << frame
		m.order << .scoped_sequence
	} $else $if T is Sequence[TypeList] {
		m.type_sequences << frame
		m.order << .type_sequence
	} $else $if T is TypeOperand {
		m.operands << frame
		m.order << .type_operand
	} $else $if T is bool {
		m.flags << frame
		m.order << .flag
	} $else {
		$compile_error('unsupported continuation payload')
	}
}

fn (mut p Parser) call[A, B](state A,
	entry fn (mut Parser, A, Parsed) Parsed, parent B,
	resume fn (mut Parser, B, Parsed) Parsed) Parsed {
	p.machine.push(parent, resume)
	return p.invoke(state, entry, Parsed{})
}

fn (mut p Parser) tail_call[T](state T,
	entry fn (mut Parser, T, Parsed) Parsed) Parsed {
	return p.invoke(state, entry, Parsed{})
}

fn (mut p Parser) drive() {
	mut result := Parsed{}
	for p.machine.order.len > 0 {
		storage := p.machine.order.pop()
		result = p.resume(storage, result)
	}
}

fn (mut p Parser) resume(storage Storage, result Parsed) Parsed {
	match storage {
		.marker {
			frame := p.machine.markers.pop()
			return frame.run(mut p, frame.state, result)
		}
		.node {
			frame := p.machine.nodes.pop()
			return frame.run(mut p, frame.state, result)
		}
		.expression {
			frame := p.machine.expressions.pop()
			return frame.run(mut p, frame.state, result)
		}
		.values {
			frame := p.machine.values.pop()
			return frame.run(mut p, frame.state, result)
		}
		.statement {
			frame := p.machine.statements.pop()
			return frame.run(mut p, frame.state, result)
		}
		.types {
			frame := p.machine.types.pop()
			return frame.run(mut p, frame.state, result)
		}
		.type_mode {
			frame := p.machine.modes.pop()
			return frame.run(mut p, frame.state, result)
		}
		.scoped {
			frame := p.machine.scoped.pop()
			return frame.run(mut p, frame.state, result)
		}
		.scope {
			frame := p.machine.scopes.pop()
			return frame.run(mut p, frame.state, result)
		}
		.delimited {
			frame := p.machine.delimited.pop()
			return frame.run(mut p, frame.state, result)
		}
		.sequence {
			frame := p.machine.sequences.pop()
			return frame.run(mut p, frame.state, result)
		}
		.scoped_sequence {
			frame := p.machine.scoped_sequences.pop()
			return frame.run(mut p, frame.state, result)
		}
		.type_sequence {
			frame := p.machine.type_sequences.pop()
			return frame.run(mut p, frame.state, result)
		}
		.type_operand {
			frame := p.machine.operands.pop()
			return frame.run(mut p, frame.state, result)
		}
		.flag {
			frame := p.machine.flags.pop()
			return frame.run(mut p, frame.state, result)
		}
	}
}

fn (mut p Parser) finish(node Node, _ Parsed) Parsed {
	return p.complete(node.marker, node.kind)
}

fn (mut p Parser) wrapped[A, B](state A,
	entry fn (mut Parser, A, Parsed) Parsed, node Node,
	parent B, resume fn (mut Parser, B, Parsed) Parsed) Parsed {
	p.machine.push(parent, resume)
	return p.call(state, entry, node, Parser.finish)
}

fn (mut p Parser) continue_with[T](state T,
	resume fn (mut Parser, T, Parsed) Parsed, value Parsed) Parsed {
	return p.invoke(state, resume, value)
}

fn (mut p Parser) call_with[A, B](state A,
	entry fn (mut Parser, A, Parsed) Parsed, result Parsed,
	parent B, resume fn (mut Parser, B, Parsed) Parsed) Parsed {
	p.machine.push(parent, resume)
	return p.invoke(state, entry, result)
}

fn (mut p Parser) invoke[T](state T,
	entry fn (mut Parser, T, Parsed) Parsed, input Parsed) Parsed {
	if p.machine.invoking {
		p.machine.push(state, entry)
		return input
	}
	p.machine.invoking = true
	result := entry(mut p, state, input)
	p.machine.invoking = false
	return result
}
