module parser

import modules.syntax

enum Step as u8 {
	expression
	tail
	complete
	group_end
	arguments
	argument_end
	index_start
	index_end
	slice_end
	string_parts
	interpolation_end
}

enum Power as u8 {
	lowest
	logical_or
	logical_and
	comparison
	sum
	product
	power
	prefix
}

struct Binding {
	left  Power
	right Power
}

struct Task {
	step   Step
	power  Power
	marker int
	kind   syntax.Kind
}

fn (mut p Parser) run(task Task) {
	match task.step {
		.expression { p.expression(task.power) }
		.tail { p.tail(task.power) }
		.complete { p.complete(task.marker, task.kind) }
		.group_end {
			p.expect(.right_paren)
			p.complete(task.marker, .group_expression)
		}
		.arguments, .argument_end { p.arguments(task) }
		.index_start { p.index_start(task.marker) }
		.index_end { p.index_end(task.marker) }
		.slice_end {
			p.expect(.right_bracket)
			p.complete(task.marker, .slice_expression)
		}
		.string_parts { p.string_parts(task.marker) }
		.interpolation_end {
			if p.current() == .colon {
				p.format_spec()
			}
			p.expect(.interpolation_end)
			p.complete(task.marker, .interpolation)
		}
	}
}

fn (mut p Parser) expression(power Power) {
	marker := p.start()
	p.tasks << Task{ step: .tail, power: power }
	match p.current() {
		.identifier {
			p.bump()
			p.complete(marker, .name)
		}
		.number, .character, .raw_string,
		.kw_true, .kw_false, .kw_none, .kw_nil {
			p.bump()
			p.complete(marker, .literal)
		}
		.minus, .ampersand, .logical_and, .star, .bang, .bit_not, .arrow {
			p.bump()
			finish := Task{
				step:   .complete
				marker: marker
				kind:   .prefix_expression
			}
			p.tasks << finish
			p.tasks << Task{ step: .expression, power: .prefix }
		}
		.left_paren {
			p.bump()
			p.tasks << Task{ step: .group_end, marker: marker }
			p.tasks << Task{ step: .expression }
		}
		.string_start {
			p.bump()
			p.tasks << Task{ step: .string_parts, marker: marker }
		}
		.dot {
			p.bump()
			p.member(marker)
		}
		.eof, .right_paren, .right_bracket, .right_brace,
		.interpolation_end, .string_end, .comma, .semicolon, .colon, .range {
			p.report(.expected_expression, .eof)
			p.complete(marker, .missing)
		}
		else {
			p.report(.expected_expression, .eof)
			p.bump()
			p.complete(marker, .error)
		}
	}
}

fn (mut p Parser) tail(minimum Power) {
	kind := p.current()
	if binding := p.binary_binding() {
		if u8(binding.left) < u8(minimum) {
			return
		}
		marker := p.precede()
		p.bump()
		if kind == .bang {
			p.bump()
		}
		p.tasks << Task{ step: .tail, power: minimum }
		finish := Task{
			step:   .complete
			marker: marker
			kind:   .binary_expression
		}
		p.tasks << finish
		p.tasks << Task{ step: .expression, power: binding.right }
		return
	}
	match kind {
		.left_paren, .left_bracket, .gated_left_bracket {}
		.dot, .question, .bang, .increment, .decrement {}
		else { return }
	}
	marker := p.precede()
	p.bump()
	p.tasks << Task{ step: .tail, power: minimum }
	match kind {
		.left_paren { p.tasks << Task{ step: .arguments, marker: marker } }
		.left_bracket, .gated_left_bracket {
			p.tasks << Task{ step: .index_start, marker: marker }
		}
		.dot { p.member(marker) }
		else { p.complete(marker, .postfix_expression) }
	}
}

fn (mut p Parser) member(marker int) {
	if p.current().is_keyword() {
		p.bump()
	} else {
		p.expect(.identifier)
	}
	p.complete(marker, .member_expression)
}

fn (p &Parser) binary_binding() ?Binding {
	return match p.current() {
		.logical_or { Binding{.logical_or, .logical_and} }
		.logical_and { Binding{.logical_and, .comparison} }
		.equal, .not_equal, .less, .less_equal, .greater, .greater_equal,
		.kw_in, .kw_is {
			Binding{.comparison, .sum}
		}
		.plus, .minus, .pipe, .caret { Binding{.sum, .product} }
		.star, .slash, .percent, .left_shift, .right_shift, .unsigned_shift,
		.ampersand {
			Binding{.product, .power}
		}
		.power { Binding{.power, .power} }
		.bang {
			match p.input.kinds[p.cursor + 1] {
				.kw_in, .kw_is { Binding{.comparison, .sum} }
				else { none }
			}
		}
		else { none }
	}
}
