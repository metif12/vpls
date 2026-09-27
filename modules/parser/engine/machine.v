module parser

import modules.syntax { Completed, Kind, Marker }

type Rule[T] = fn (mut Parser, T) Dispatch

type NodeRule[T] = fn (mut Parser, T, syntax.Completed) Dispatch

struct Dispatch {
	run fn (mut Parser) Dispatch @[required]
}

struct Invocation[T] {
	state T       @[required]
	run   Rule[T] @[required]
}

struct Receiver[T] {
	state T           @[required]
	run   NodeRule[T] @[required]
}

struct Delivery[T] {
	state T           @[required]
	node  Completed   @[required]
	run   NodeRule[T] @[required]
}

struct Reception {
	depth int
	bind  fn (mut Parser, Completed) Dispatch @[required]
}

fn (mut p Parser) queue[T](state T,
	entry Rule[T]) Dispatch {
	frame := Invocation[T]{state, entry}
	return p.enqueue(frame)
}

fn (mut p Parser) enqueue[T](frame T) Dispatch {
	mut pool := p.machine.pool[T]()
	pool.items << frame
	return Dispatch{dispatch[T]}
}

fn dispatch[T](mut p Parser) Dispatch {
	mut pool := p.machine.pool[T]()
	frame := pool.items.pop()
	return frame.run(mut p, frame.state)
}

fn (mut p Parser) wait[T](state T, resume Rule[T]) {
	next := p.queue(state, resume)
	p.machine.order << next
}

fn (mut p Parser) listen[T](state T, resume NodeRule[T]) {
	frame := Receiver[T]{state, resume}
	p.subscribe(frame)
}

fn (mut p Parser) subscribe[T](frame T) {
	mut pool := p.machine.pool[T]()
	pool.items << frame
	reception := Reception{p.machine.order.len, bind[T]}
	p.machine.receptions << reception
}

fn bind[T](mut p Parser, node Completed) Dispatch {
	mut pool := p.machine.pool[T]()
	frame := pool.items.pop()
	return p.continue_with(frame.state, frame.run, node)
}

fn (mut p Parser) call[A, B](state A,
	entry Rule[A], parent B, resume Rule[B]) Dispatch {
	p.wait(parent, resume)
	return p.queue(state, entry)
}

fn (mut p Parser) then[T](entry fn (mut Parser) Dispatch,
	parent T, resume Rule[T]) Dispatch {
	p.wait(parent, resume)
	return Dispatch{entry}
}

fn (mut p Parser) read[A, B](state A,
	entry Rule[A], parent B,
	resume NodeRule[B]) Dispatch {
	p.listen(parent, resume)
	return p.queue(state, entry)
}

fn (mut p Parser) read_entry[T](entry fn (mut Parser) Dispatch,
	parent T, resume NodeRule[T]) Dispatch {
	p.listen(parent, resume)
	return Dispatch{entry}
}

fn (mut p Parser) wrapped[A, B](state A,
	entry Rule[A], node Node,
	parent B, resume NodeRule[B]) Dispatch {
	p.listen(parent, resume)
	p.wait(node, Parser.finish)
	return p.queue(state, entry)
}

fn (mut p Parser) wrap_then[A, B](state A,
	entry Rule[A], node Node,
	parent B, resume Rule[B]) Dispatch {
	p.wait(parent, resume)
	p.wait(node, Parser.finish)
	return p.queue(state, entry)
}

fn (mut p Parser) enclosed[T](entry fn (mut Parser) Dispatch,
	node Node, parent T,
	resume NodeRule[T]) Dispatch {
	p.listen(parent, resume)
	p.wait(node, Parser.finish)
	return Dispatch{entry}
}

fn (mut p Parser) continue_with[T](state T,
	resume NodeRule[T], node Completed) Dispatch {
	frame := Delivery[T]{state, node, resume}
	return p.deliver(frame)
}

fn (mut p Parser) deliver[T](frame T) Dispatch {
	mut pool := p.machine.pool[T]()
	pool.items << frame
	return Dispatch{deliver[T]}
}

fn deliver[T](mut p Parser) Dispatch {
	mut pool := p.machine.pool[T]()
	frame := pool.items.pop()
	return frame.run(mut p, frame.state, frame.node)
}

fn (mut p Parser) call_with[A, B](state A,
	entry NodeRule[A], node Completed,
	parent B, resume Rule[B]) Dispatch {
	p.wait(parent, resume)
	return p.continue_with(state, entry, node)
}

fn (mut p Parser) finish(node Node) Dispatch {
	return p.complete(node.marker, node.kind)
}

fn (mut p Parser) complete(marker Marker, kind Kind) Dispatch {
	node := p.events.complete(marker, kind)
	return p.emit(node)
}

fn (mut p Parser) emit(node Completed) Dispatch {
	if p.machine.receptions.len == 0 {
		return p.advance()
	}
	reception := p.machine.receptions.last()
	if reception.depth != p.machine.order.len {
		return p.advance()
	}
	p.machine.receptions.pop()
	return reception.bind(mut p, node)
}

fn (mut p Parser) advance() Dispatch {
	if p.machine.order.len == 0 {
		return Dispatch{Parser.stop}
	}
	return p.machine.order.pop()
}

fn (mut p Parser) stop() Dispatch {
	return Dispatch{Parser.stop}
}

fn (mut p Parser) drive(first Dispatch) {
	mut next := first
	stop := Dispatch{Parser.stop}
	for next.run != stop.run {
		next = next.run(mut p)
	}
	assert p.machine.order.len == 0
	assert p.machine.receptions.len == 0
}
