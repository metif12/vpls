module main

import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import strings

fn (b Benchmark) run_reparses() ! {
	for size in [10, 1000] {
		b.reparse_tail(size)!
	}
}

fn (b Benchmark) reparse_tail(size int) ! {
	mut revisions := parser.ParseBuffer{}
	mut declarations := strings.new_builder(size * 64)
	for slot in 0 .. size {
		declaration := 'fn item${slot}(value int) int { return value }\n'
		declarations.write_string(declaration)
	}
	original := declarations.str()
	forms := [original, '// edited\n' + original + 'fn appended() {}\n']
	mut parsed := EntryPoint.file.parse(Lexed.new(original))!
	mut sampling := Sampling{ batch: b.scaled(100) }
	mut checksum := u64(0)
	mut revision := 0
	for sampling.next() {
		revision++
		parsed = revisions.revise(parsed, forms[revision % 2])!
		if parsed.lexical.len + parsed.diagnostics.len != 0 {
			panic('reparse: benchmark expectation failed')
		}
		checksum += u64(parsed.tree.root().end)
	}
	label := 'parser/${size}/prefix-and-tail'
	sampling.report(label)
	println('${label} checksum=${checksum}')
}
