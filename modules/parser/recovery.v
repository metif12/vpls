module parser

struct Checkpoint {
	index int
}

fn (p &Parser) checkpoint() Checkpoint {
	return Checkpoint{p.cursor}
}

fn (mut p Parser) progress(cursor Checkpoint) {
	if p.cursor != cursor.index || p.current() == .eof {
		return
	}
	marker := p.events.start()
	p.report(.unexpected_token, .eof)
	p.bump()
	p.events.complete(marker, .error)
}

struct Repetition[T] {
	state      T          @[required]
	checkpoint Checkpoint @[required]
	run        fn (mut Parser, T, Checkpoint) Dispatch @[required]
}

fn (mut p Parser) repeat[T](state T,
	resume fn (mut Parser, T, Checkpoint) Dispatch) {
	frame := Repetition[T]{state, p.checkpoint(), resume}
	p.save_repetition(frame)
}

fn (mut p Parser) save_repetition[T](frame T) {
	mut pool := p.machine.pool[T]()
	pool.items << frame
	p.machine.order << Dispatch{repeat[T]}
}

fn repeat[T](mut p Parser) Dispatch {
	mut pool := p.machine.pool[T]()
	frame := pool.items.pop()
	return frame.run(mut p, frame.state, frame.checkpoint)
}
