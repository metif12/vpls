module parser

import modules.syntax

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
		operator := match kind {
			.bang { p.input.kinds[p.cursor + 1] }
			else { kind }
		}
		p.bump()
		if kind == .bang {
			p.bump()
		}
		p.tasks << Task{ step: .tail, power: minimum }
		step, node := match operator {
			.kw_is { Step.type_expression, syntax.Kind.type_test_expression }
			.kw_as { Step.type_expression, syntax.Kind.cast_expression }
			else { Step.expression, syntax.Kind.binary_expression }
		}
		finish := Task{ step: .complete, marker: marker, kind: node }
		p.tasks << finish
		p.tasks << Task{ step: step, power: binding.right }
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
		.kw_as { Binding{.prefix, .prefix} }
		.bang {
			match p.input.kinds[p.cursor + 1] {
				.kw_in, .kw_is { Binding{.comparison, .sum} }
				else { none }
			}
		}
		else { none }
	}
}
