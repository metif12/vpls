module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import strings

fn (b Benchmark) run_reparses() ! {
	for size in [10, 1000] {
		b.reparse_tail(size)!
	}
}

fn (b Benchmark) reparse_tail(size int) ! {
	mut declarations := strings.new_builder(size * 64)
	for slot in 0 .. size {
		declaration := 'fn item${slot}(value int) int { return value }\n'
		declarations.write_string(declaration)
	}
	original := declarations.str()
	forms := [original, '// edited\n' + original + 'fn appended() {}\n']
	mut parsed := Parse.file(Lexed.new(original))!
	batch := Benchmark{int_max(1, b.iterations / 100)}
	mut sampling := Sampling{ iterations: batch.iterations }
	mut checksum := u64(0)
	mut revision := 0
	for sampling.next() {
		revision++
		parsed = parsed.revise(forms[revision % 2])!
		assert parsed.lexical.len + parsed.diagnostics.len == 0
		checksum += u64(parsed.tree.root().end)
	}
	label := 'parser/${size}/prefix-and-tail'
	batch.report(label, sampling.elapsed[1..])
	println('${label} checksum=${checksum}')
}
