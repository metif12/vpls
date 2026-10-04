module parser

import modules.lexer { Lexed }
import modules.syntax { Completed, Marker }
import modules.testkit.syntax as syntaxkit { Shape }

fn test_queue_does_not_execute_grammar() {
	mut p := Parser{ input: Lexed.new('x') }
	root := p.events.start()
	group := p.events.start()
	receive := NodeRule[Marker](Parser.verify_received_name)
	next := p.read(Expression{}, Parser.expression, group, receive)
	assert p.cursor == 0
	assert p.machine.expressions.items.len == 1
	assert p.machine.markers_receivers.items.len == 1
	p.drive(next)
	assert p.cursor == 1
	p.bump()
	p.events.complete(root, .root)
	tree := p.events.build('x')!
	shape := Shape.new(tree, [])
	assert shape.kinds == [.group_expression, .name]
	p.verify_drained()
}

fn (mut p Parser) verify_received_name(marker Marker,
	left Completed) Dispatch {
	assert p.events.kind(left) == .name
	assert p.current() == .eof
	return p.complete(marker, .group_expression)
}

fn test_node_delivery_only_binds_the_queued_receiver() {
	mut p := Parser{ input: Lexed.new('x') }
	root := p.events.start()
	outer := p.events.start()
	inner := p.events.start()
	name := p.events.start()
	p.bump()
	left := p.events.complete(name, .name)
	direct := p.continue_with(outer, Parser.insert_missing_name, left)
	p.listen(inner, Parser.insert_missing_name)
	bound := p.emit(left)
	for index, next in [bound, direct] {
		assert p.diagnostics.len == index
		assert p.machine.marker_deliveries.items.len == 2 - index
		p.drive(next)
		assert p.diagnostics.len == index + 1
	}
	p.bump()
	p.events.complete(root, .root)
	tree := p.events.build('x')!
	shape := Shape.new(tree, [])
	expected := [
		syntax.Kind.group_expression,
		.group_expression,
		.name,
		.missing,
		.missing,
	]
	assert shape.kinds == expected
	p.verify_drained()
}

fn (mut p Parser) insert_missing_name(marker Marker,
	left Completed) Dispatch {
	assert p.events.kind(left) == .name
	p.expect(.identifier)
	return p.complete(marker, .group_expression)
}

fn test_receiver_ignores_inner_completions_and_empty_steps() {
	sources := [
		"fn [x] () { value := 'text'; return x }",
		'f(Item{value: 1}, a + b * c).field',
		'if ready { value } else { fallback }',
		'fn () { for {} }',
		'fn [x',
	]
	for source in sources {
		mut p := Parser{ input: Lexed.new(source) }
		p.events.start()
		p.trivia()
		next := p.queue(Expression{}, Parser.expression)
		p.drive(next)
		p.verify_drained()
	}
}

fn test_pending_frames_of_same_type_preserve_order() {
	mut p := Parser{ input: Lexed.new('x') }
	root := p.events.start()
	outer := Node{p.events.start(), .group_expression}
	inner := Node{p.events.start(), .name}
	next := p.call(inner, Parser.consume_name, outer, Parser.finish)
	assert p.machine.nodes.items.len == 2
	assert p.cursor == 0
	p.drive(next)
	p.bump()
	p.events.complete(root, .root)
	tree := p.events.build('x')!
	shape := Shape.new(tree, [])
	assert shape.kinds == [.group_expression, .name]
	p.verify_drained()
}

fn (mut p Parser) consume_name(node Node) Dispatch {
	p.bump()
	return p.finish(node)
}

fn (p &Parser) verify_drained() {
	assert p.machine.order.len == 0
	assert p.machine.receptions.len == 0

	$for field in Machine.fields {
		$if field.typ is $struct {
			assert p.machine.$(field.name).items.len == 0
		}
	}
}
