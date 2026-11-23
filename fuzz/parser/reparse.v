module main

import modules.testkit.semantic { ItemModel }
import modules.testkit.syntax { Shape }
import modules.hir { Surface }
import modules.lexer { Lexed }
import modules.parser { EntryPoint, Parse }
import rand

struct IncrementalCase {
	entry   EntryPoint
	initial string
}

fn IncrementalCase.random() !IncrementalCase {
	incremental_file := 'module app\nimport net.http as web\n' +
		'struct Item { value int }\n' +
		'fn (item Item) read[T](value T) T { return value }\n' +
		'fn first(x int) int { return x + 1 }\n' +
		'$if linux { fn second(y int) int { return y + 2 } }\n'
	entries := [EntryPoint.file, .declarations, .expression, .type_expression]
	entry := entries[rand.intn(entries.len)!]
	initial := match entry {
		.file, .declarations { incremental_file }
		.expression { 'first(value + 1)' }
		.type_expression { 'map[string][]&Item' }
	}
	return IncrementalCase{entry, initial}
}

fn (c IncrementalCase) edit(before string) !string {
	base := if before.len == 0 { c.initial } else { before }
	return match rand.intn(10)! {
		0 { '\n' + base }
		1 { base.replace(' + 1', ' + 100') }
		2 { base.replace('return y', 'copy := y\nreturn copy') }
		3 { '// prefix\n' + base + 'fn added() {}\n' }
		4 { base + 'const other = fn () int { return 1 }\n' }
		5 { base.replace('fn added() {}', '') }
		6 { base.replace('value int', 'value string') }
		7 { base.replace('net.http as web', 'os') }
		8 { base.replace('read[T]', 'read[T, U]') }
		else { Campaign.mutate(base)! }
	}
}

fn (c IncrementalCase) verify(updated &Parse, cold &Parse) ! {
	source := cold.tree.source
	if c.entry == .declarations {
		incremental := Surface.lower(updated.tree)
		expected := Surface.lower(cold.tree)
		ItemModel.compare(incremental, expected)
		assert incremental.origins == expected.origins, source
		full := EntryPoint.file.source(source)!
		complete := Surface.lower(full.tree)
		ItemModel.compare(expected, complete)
		assert expected.origins == complete.origins, source
		return
	}
	assert Shape.same(updated.tree, cold.tree), source
	assert updated.lexical == cold.lexical, source
	assert updated.diagnostics == cold.diagnostics, source
}

fn Campaign.incremental_parse() ! {
	mut revisions := parser.ParseBuffer{}
	case := IncrementalCase.random()!
	mut parsed := case.entry.parse(Lexed.new(case.initial))!
	mut surface := Surface.lower(parsed.tree)
	for _ in 0 .. 8 {
		before := parsed.tree.source
		source := case.edit(before)!
		updated := revisions.revise(parsed, source)!
		cold := case.entry.parse(Lexed.new(source))!
		case.verify(updated, cold)!
		surface = surface.revise(parsed.tree, updated.tree)
		expected := Surface.lower(cold.tree)
		ItemModel.compare(surface, expected)
		assert surface.origins == expected.origins, source
		assert parsed.tree.source == before
		parsed = updated
	}
}
