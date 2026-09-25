module parser

struct Sequence[T] {
	state  T
	cursor int
}

fn (mut p Parser) progress(cursor int) {
	if p.cursor != cursor || p.current() == .eof {
		return
	}
	marker := p.start()
	p.report(.unexpected_token, .eof)
	p.bump()
	p.complete(marker, .error)
}
