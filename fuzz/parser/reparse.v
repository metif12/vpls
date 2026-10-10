module main

import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import rand

struct IncrementalCase {
	entry   EntryPoint
	initial string
}

fn IncrementalCase.random() !IncrementalCase {
	incremental_file := 'fn first(x int) int { return x + 1 }\n' +
		'$if linux { fn second(y int) int { return y + 2 } }\n'
	entry := [EntryPoint.file, .expression, .type_expression][rand.intn(3)!]
	initial := match entry {
		.file { incremental_file }
		.expression { 'first(value + 1)' }
		.type_expression { 'map[string][]&Item' }
	}
	return IncrementalCase{entry, initial}
}

fn (c IncrementalCase) edit(before string) !string {
	base := if before.len == 0 { c.initial } else { before }
	return match rand.intn(7)! {
		0 { '\n' + base }
		1 { base.replace(' + 1', ' + 100') }
		2 { base.replace('return y', 'copy := y\nreturn copy') }
		3 { '// prefix\n' + base + 'fn added() {}\n' }
		4 { base + 'const other = fn () int { return 1 }\n' }
		5 { base.replace('fn added() {}', '') }
		else { Campaign.mutate(base.bytes())!.bytestr() }
	}
}

fn Campaign.incremental_parse() ! {
	case := IncrementalCase.random()!
	mut parsed := case.entry.parse(Lexed.new(case.initial))!
	for _ in 0 .. 8 {
		before := parsed.tree.source
		source := case.edit(before)!
		updated := parsed.revise(source)!
		cold := case.entry.parse(Lexed.new(source))!
		assert *updated.tree == *cold.tree, source
		assert updated.lexical == cold.lexical, source
		assert updated.diagnostics == cold.diagnostics, source
		assert parsed.tree.source == before
		parsed = updated
	}
}
