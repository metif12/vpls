module parser

import modules.syntax { Completed, Kind, Marker }

type Rule[T] = fn (mut Parser, T) Dispatch

type ExpressionTail = Expression
type SeriesTail = Series

type Dispatch = AsmGroup
	| AttributePlacement
	| Entry
	| Expression
	| ExpressionTail
	| Finished
	| FunctionName
	| Invocation[bool]
	| Invocation[syntax.Marker]
	| Invocation[Node]
	| Invocation[Scope]
	| Invocation[Scoped]
	| ListStart
	| Node
	| RangeTail
	| Sequence
	| Series
	| SeriesTail
	| Statement
	| TypeMode
	| TypeOperand

fn (d Dispatch) execute(mut state Parser) Dispatch {
	return match d {
		Finished { d }
		Entry { d.resume(mut state) }
		Expression, ExpressionTail, RangeTail { d.resume(mut state) }
		Series, SeriesTail, ListStart, Sequence { d.resume(mut state) }
		TypeMode, TypeOperand, FunctionName { d.resume(mut state) }
		Node, AsmGroup, AttributePlacement, Statement {
			d.resume(mut state)
		}
		Invocation[bool], Invocation[syntax.Marker], Invocation[Node],
		Invocation[Scope], Invocation[Scoped] {
			d.resume(mut state)
		}
	}
}

struct Finished {}

struct Entry {
	resume fn (mut Parser) Dispatch @[required]
}

struct Invocation[T] {
	state T       @[required]
	run   Rule[T] @[required]
}

fn (call Invocation[T]) resume(mut state Parser) Dispatch {
	return call.run(mut state, call.state)
}

fn (mut p Parser) wait[T](state T, resume Rule[T]) {
	next := Invocation[T]{state, resume}
	p.pending << next
}

fn (mut p Parser) then[T](entry Dispatch,
	parent T, resume Rule[T]) Dispatch {
	p.wait(parent, resume)
	return entry
}

fn (mut p Parser) wrap(parent Dispatch, body Dispatch) Dispatch {
	p.pending << parent
	return body
}

fn (node Node) resume(mut state Parser) Dispatch {
	return state.complete(node.marker, node.kind)
}

fn (mut p Parser) complete(marker Marker, kind Kind) Dispatch {
	node := p.builder.complete(marker, kind)
	return p.emit(node)
}

fn (mut p Parser) emit(node Completed) Dispatch {
	p.result = node
	return p.advance()
}

fn (mut p Parser) advance() Dispatch {
	if p.pending.len == 0 {
		return Finished{}
	}
	return p.pending.pop()
}

fn (mut p Parser) drive(first Dispatch) {
	mut next := first
	mut steps := 0
	for next !is Finished {
		if p.input.control.checkpoint(steps) {
			return
		}
		steps++
		next = next.execute(mut p)
	}
	if p.input.control.checkpoint(0) {
		return
	}
	assert p.pending.len == 0
}
