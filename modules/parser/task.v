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
	type_expression
	array_element
	map_value
	type_list
	type_items
	type_separator
	type_parameter
	parameter_end
	function_result
	typeof_end
}

struct Task {
	step   Step
	power  Power
	kind   syntax.Kind
	marker int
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
		.type_expression { p.type_expression() }
		.array_element, .map_value { p.type_element(task) }
		.type_list, .type_items, .type_separator { p.type_items(task) }
		.type_parameter, .parameter_end { p.type_parameter(task) }
		.function_result { p.function_result(task.marker) }
		.typeof_end {
			p.expect(.right_paren)
			p.type_qualification()
			p.complete(task.marker, .typeof_type)
		}
		.interpolation_end {
			if p.current() == .colon {
				p.format_spec()
			}
			p.expect(.interpolation_end)
			p.complete(task.marker, .interpolation)
		}
	}
}
