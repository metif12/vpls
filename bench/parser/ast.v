module main

import modules.ast { Children, Function, Parameter }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Element }

fn (b Benchmark) run_ast() ! {
	header := 'fn (mut r Item) visit(x, y int, rest ...string) ![]Item '
	body := '{\n' + ' local := fn (hidden bool) {}\n'.repeat(100) + '}\n'
	source := (header + body).repeat(200)
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	batch := Benchmark{int_max(1, b.iterations / 100)}
	mut sampling := Sampling{ iterations: batch.iterations }
	mut checksum := 0
	root := parsed.tree.root()
	for sampling.next() {
		size := Benchmark.signatures(root) or { panic('missing signature') }
		checksum += size
	}
	batch.report('ast/cached-parameter-views', sampling.elapsed[1..])
	println('ast bytes=${source.len}; declarations=200; checksum=${checksum}')
}

fn Benchmark.signatures(root Element) ?int {
	mut checksum := 0
	mut functions := Children.new[Function](root)
	for function in functions {
		checksum += Benchmark.signature_size(function)?
	}
	return checksum
}

fn Benchmark.signature_size(f Function) ?int {
	mut checksum := int(f.receiver()?.typ()?.syntax.kind)
	mut parameters := f.parameters()
	for parameter in parameters {
		checksum += Benchmark.parameter_size(parameter)?
	}
	return checksum
}

fn Benchmark.parameter_size(parameter Parameter) ?int {
	mut checksum := int(parameter.typ()?.syntax.kind)
	mut names := parameter.names()
	for name in names {
		checksum += name.end - name.start
	}
	return checksum
}
