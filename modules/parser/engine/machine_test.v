module parser

import modules.lexer { Lexed }
import modules.syntax { Marker }

fn test_reuse_discards_abandoned_frames_and_recovery_state() {
	mut p := Parser{ entry: .expression }
	p.reset(Lexed.new('old\nvalue'), .record)
	root := p.builder.start()
	p.bump()
	p.peek()
	p.report(.expected_token, .right_paren)
	receive := Rule[Marker](Parser.verify_received_name)
	p.then(Expression{}, root, receive)
	p.pending << Node{root, .root}
	assert p.pending.len > 0
	assert p.diagnostics.len > 0
	source := 'next(1)'
	parsed := p.parse[&Parse](Lexed.new(source))!
	fresh := EntryPoint.expression.source(source)!
	assert (parsed.tree).root().same_syntax((fresh.tree).root())
	assert parsed.diagnostics == fresh.diagnostics
	assert p.pending.len == 0
}

fn (mut p Parser) verify_received_name(marker Marker) Dispatch {
	left := p.completed()
	assert left.kind == .name
	assert p.current() == .eof
	return p.complete(marker, .group_expression)
}

fn test_parser_release_preserves_trees_and_resets_the_builder() {
	input := Lexed.new('fn first() { one() }')
	mut p := Parser{ entry: .file }
	p.recognize(input, .record)!
	first := p.builder.build(input.source)!
	p = Parser{ entry: .file }
	p.reset(Lexed.new(''), .record)
	root := p.builder.start()
	p.bump()
	assert p.current() == .eof
	p.builder.token(.eof, 0)
	p.builder.complete(root, .root)
	empty := p.builder.build('')!
	assert empty.root().end == 0
	mut tokens := empty.root().children()
	assert tokens.next()?.token == .eof
	assert tokens.next() == none
	assert p.pending.len == 0
	p = Parser{ entry: .file }
	p.reset(Lexed.new(''), .record)
	gc_collect()
	mut nodes := first.root().children()
	assert nodes.node()?.kind == .function_declaration
}
