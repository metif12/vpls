module parser

import modules.lexer { Lexed }
import modules.testkit.syntaxshape { Shape }
import modules.testkit.syntaxmodel { SyntaxModel }

fn test_sql_queries_keep_clauses_and_host_expressions() {
	queries := [
		'select from User where age >= minimum && name like pattern',
		'select id, name from User order by name desc limit size offset start',
		'select count from User where id in [1, 2]',
		'select from User left join Team on User.team_id == Team.id',
		'insert make_user() into User',
		'upsert user into User',
		'update User set name = value, age = age + 1 where id == key',
		'delete from User where name !like pattern',
		'create table User\ndrop table Team',
		'dynamic select from User where { if active { enabled == true } }',
		'dynamic update User set changes where id == key',
	]
	for query in queries {
		source := 'sql connection.db { ${query} } or { panic(err) }'
		input := Lexed.new(source)
		parsed := Parse.expression(input)!
		assert parsed.diagnostics.len == 0, '${query}: ${parsed.diagnostics}'
		model := SyntaxModel{ input: input }
		model.verify(parsed)
		shape := Shape.new(parsed.tree, [])
		assert shape.kinds.filter(it == .sql_expression).len == 1
		assert shape.kinds.contains(.sql_statement)
	}
	source := 'sql db { select from User where name like pattern limit size }'
	parsed := Parse.expression(Lexed.new(source))!
	shape := Shape.new(parsed.tree, [.sql_clause, .sql_binary_expression])
	clauses := ['from User', 'where name like pattern', 'limit size']
	assert shape.texts[.sql_clause] == clauses
	assert shape.texts[.sql_binary_expression] == ['name like pattern']
}

fn test_asm_constraints_reuse_host_parser() {
	source := 'asm volatile amd64 {\n' +
		'loop:\n mov rax, [rbx + 8]\n add rax, value\n' +
		'; +m (*target) as target\n =r (result)\n' +
		'; r (values[index + 1]) as value\n' +
		'; memory\n cc\n; done\n}'
	input := Lexed.new(source)
	parsed := Parse.expression(input)!
	assert parsed.diagnostics.len == 0, parsed.diagnostics.str()
	model := SyntaxModel{ input: input }
	model.verify(parsed)
	shape := Shape.new(parsed.tree, [.asm_constraint, .index_expression])
	expected := [
		'+m (*target) as target',
		'=r (result)',
		'r (values[index + 1]) as value',
	]
	assert shape.texts[.asm_constraint] == expected
	assert shape.texts[.index_expression] == ['values[index + 1]']
	assert shape.kinds.contains(.asm_label)
	assert shape.kinds.contains(.asm_clobbers)
	assert shape.kinds.contains(.asm_labels)
}

fn test_asm_architectures_and_raw_templates() {
	sources := [
		'asm amd64 raw intel { "mov rax, rbx" ; ; ; memory }',
		'asm goto amd64 { jmp label ; ; ; ; label }',
		'asm ia-32 { mov eax, [ebx + 4] }',
		'asm arm64 { ld1 {v0.4s, v1.4s}, [x0] }',
		'asm loongarch64 { csrrd value, 0x0 ; =r (value) }',
		'asm riscv64 { add value, zero, zero ; =r (value) }',
		'asm wasm { local.get value\ni32.const 0 }',
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
	}
}

fn test_embedded_recovery_rejects_missing_required_parts() {
	sources := [
		'sql db { dynamic',
		'sql db { dynamic }',
		'sql db { select from }',
		'sql db { insert value User }',
		'sql db { update User set value = }',
		'sql db { select from User where }',
		'asm { nop }',
		'asm amd64 { mov rax, [rbx }',
		'asm amd64 { ; =r () }',
		'asm amd64 { ; =r (value }',
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, source
		assert parsed.tree.root().text() == source
	}
	prefixes := [
		'sql db { select from',
		'sql db { dynamic',
		'asm amd64 { mov rax, [',
	]
	for prefix in prefixes {
		source := 'fn broken() { ${prefix}\nfn next() {}'
		parsed := Parse.file(Lexed.new(source))!
		shape := Shape.new(parsed.tree, [.function_declaration])
		functions := shape.texts[.function_declaration]
		assert functions.last() == 'fn next() {}', source
	}
}
