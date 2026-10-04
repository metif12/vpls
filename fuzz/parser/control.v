module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { SyntaxModel }
import rand
import strings

const control_headers = {
	'if ready {':                    Kind.if_expression
	'if value := fetch() {':         .guard_expression
	'for {':                         .for_statement
	'for ready {':                   .condition_clause
	'for (value in items) {':        .condition_clause
	'for key, mut value in items {': .iterator_clause
	'for i in start + 1 .. end {':   .range_expression
	'for i := 0; i < count; i++ {':  .for_clause
}

const control_prefixes = control_headers.keys()

fn Campaign.control_flow() ! {
	ending := ['\n', '\r\n', '\r'][rand.intn(3)!]
	mut builder := strings.new_builder(0)
	mut branches := []bool{}
	mut expected := {
		Kind.if_expression:        0
		Kind.guard_expression:     0
		Kind.for_statement:        0
		Kind.condition_clause:     0
		Kind.iterator_clause:      0
		Kind.range_expression:     0
		Kind.for_clause:           0
		Kind.block:                1
		Kind.expression_statement: 1
	}
	builder.write_string('fn generated() {')
	builder.write_string(ending)
	for _ in 0 .. 1 + rand.intn(12)! {
		prefix := control_prefixes[rand.intn(control_prefixes.len)!]
		kind := control_headers[prefix]
		branch := kind in [.if_expression, .guard_expression]
		builder.write_string(prefix)
		builder.write_string(ending)
		branches << branch
		expected[kind]++
	}
	conditionals := expected[.if_expression] + expected[.guard_expression]
	ranges := expected[.range_expression]
	clauses := expected[.for_clause]
	loops := expected[.condition_clause] + expected[.iterator_clause]
	expected[.if_expression] = conditionals
	expected[.for_statement] += loops + ranges + clauses
	expected[.iterator_clause] += ranges
	expected[.block] += branches.len + conditionals
	expected[.expression_statement] += 2 * conditionals + clauses
	builder.write_string('consume()')
	builder.write_string(ending)
	for index := branches.len - 1; index >= 0; index-- {
		branch := branches[index]
		closing := if branch { '} else { fallback() }' } else { '}' }
		builder.write_string(closing)
		builder.write_string(ending)
	}
	builder.write_u8(`}`)
	source := builder.str()
	input := Lexed.new(source)
	parsed := Parse.file(input)!
	assert parsed.diagnostics.len == 0, source
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(parsed)
	model.deterministic(parsed)!
	mut counts := map[Kind]int{}
	mut walk := parsed.tree.walk()
	for element in walk {
		counts[element.kind]++
	}
	for kind, count in expected {
		assert counts[kind] == count, '${kind}: ${source}'
	}
	bytes := Campaign.mutate(source.bytes())!
	Campaign.parse_source(Lexed.new(bytes.bytestr()))!
}
