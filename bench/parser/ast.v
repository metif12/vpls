module main

import modules.ast { Children, Function, Parameter }
import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import modules.syntax { Element }

fn (b Benchmark) run_ast() ! {
	header := 'fn (mut r Item) visit(x, y int, rest ...string) ![]Item '
	body := '{\n' + ' local := fn (hidden bool) {}\n'.repeat(100) + '}\n'
	source := (header + body).repeat(200)
	parsed := EntryPoint.file.parse(Lexed.new(source))!
	if parsed.diagnostics.len != 0 {
		panic('ast: benchmark expectation failed')
	}
	mut sampling := Sampling{ batch: b.scaled(100) }
	mut checksum := 0
	root := parsed.tree.root()
	for sampling.next() {
		size := Benchmark.signatures(root) or { panic('missing signature') }
		checksum += size
	}
	sampling.report('ast/cached-parameter-views')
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

fn Benchmark.signature_size(function Function) ?int {
	mut checksum := int(function.receiver()?.typ()?.syntax.kind)
	mut parameters := function.parameters()
	for parameter in parameters {
		checksum += Benchmark.parameter_size(parameter)?
	}
	return checksum
}

fn Benchmark.parameter_size(parameter Parameter) ?int {
	mut checksum := int(parameter.typ()?.syntax.kind)
	mut names := ast.Children.new[ast.Name](parameter.syntax)
	for name in names {
		checksum += name.last.end - name.start
	}
	return checksum
}
