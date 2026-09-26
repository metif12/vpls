module parser

fn (mut p Parser) lifetime() {
	marker := p.events.start()
	p.bump()
	if p.current() == .identifier {
		p.bump()
	}
	p.events.complete(marker, .lifetime)
}
