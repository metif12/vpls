module main

import modules.parser { Parse }
import modules.testkit.syntax as syntaxkit { Shape, SyntaxModel }
import rand
import strings

const goto_closure = 'fn () { static mut n := 0; goto done; done: return '

const runtime_forms = [
	Form{'lock state; rlock other { ', '}', .lock_expression},
	Form{'select { else { ', '}}', .select_expression},
	Form{'|mut value| { return ', '}', .lambda_expression},
	Form{'dump(', ')', .builtin_expression},
	Form{'spawn run(', ')', .launch_expression},
	Form{'channel <- ', '', .send_expression},
	Form{'if mut a, b := fetch() { ', '} else { 0 }', .guard_bindings},
	Form{'_likely_(', ')', .builtin_expression},
	Form{'consume(mut buffer, shared state, ...values, ', ')', .argument},
	Form{goto_closure, '}()', .goto_statement},
]

const runtime_expressions = ExpressionGrammar{runtime_forms, true}

const runtime_operators = [
	'+',
	'-',
	'*',
	'/',
	'%',
	'**',
	'==',
	'<',
	'[]',
	'[]=',
]

fn Campaign.extended_declarations() !&Parse {
	count := 1 + rand.intn(8)!
	ending := rand.element(source_line_endings)!
	mut builder := strings.new_builder(0)
	mut operators := []string{}
	mut clauses := []string{}
	for index in 0 .. count {
		clause := 'implements Reader[T], pkg.Writer'
		builder.write_string('struct Item_${index}[T] ${clause} {')
		builder.write_string(ending)
		builder.write_string('pub module_mut:')
		builder.write_string(ending)
		builder.write_string('volatile value int @[custom]')
		builder.write_string(ending)
		builder.write_string('}')
		builder.write_string(ending)
		operator := runtime_operators[rand.intn(runtime_operators.len)!]
		signature := 'fn (self Item_${index}) ${operator}(other int) int {'
		builder.write_string(signature)
		builder.write_string(' return other }')
		builder.write_string(ending)
		operators << operator
		clauses << clause
	}
	builder.write_string('interface Reader { read[T](value T) !T }')
	source := builder.str()
	parsed := SyntaxModel.valid(source, .file)!
	shape := Shape.new(parsed.tree, [.operator_name, .implements_clause])
	assert shape.texts[.operator_name] == operators
	assert shape.texts[.implements_clause] == clauses
	assert shape.kinds.count(it == .member_section) == count
	assert shape.kinds.count(it == .interface_method) == 1
	return parsed
}
