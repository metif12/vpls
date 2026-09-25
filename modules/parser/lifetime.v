module parser

fn (mut p Parser) lifetime() {
	marker := p.start()
	p.bump()
	if p.current() == .identifier {
		p.bump()
	}
	p.complete(marker, .lifetime)
}
