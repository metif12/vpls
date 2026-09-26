module parser

import modules.lexer

enum Power as u8 {
	lowest
	send
	logical_or
	logical_and
	comparison
	sum
	product
	power
	prefix
	handler
	address
	postfix
}

struct Binding {
	left  Power
	right Power
}

fn Binding.infix(operator lexer.Kind) ?Binding {
	comparison := Binding{.comparison, .sum}
	product := Binding{.product, .power}
	return match operator {
		.arrow { Binding{.send, .logical_or} }
		.logical_or { Binding{.logical_or, .logical_and} }
		.logical_and { Binding{.logical_and, .comparison} }
		.equal, .not_equal { comparison }
		.less, .less_equal, .greater, .greater_equal { comparison }
		.kw_in, .kw_is { comparison }
		.plus, .minus, .pipe, .caret { Binding{.sum, .product} }
		.star, .slash, .percent, .ampersand { product }
		.left_shift, .right_shift, .unsigned_shift { product }
		.power { Binding{.power, .power} }
		.kw_as { Binding{.postfix, .postfix} }
		else { none }
	}
}
