module main

import modules.hir { Registry }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { Lexical }
import modules.syntax { Tree }
import modules.vfs { FileId }
import strings

fn (b Benchmark) run_bodies() ! {
	for count in [10, 1000] {
		mut content := strings.new_builder(count * 32)
		content.write_string('fn f(seed int) {\n')
		for slot in 0 .. count {
			content.write_string('local${slot} := seed\n')
		}
		content.write_string('use(local${count - 1})\n}')
		text := content.str()
		parsed := Parse.file(Lexed.new(text))!
		mut registry := Registry.new(FileId(1))
		source := registry.source(parsed.tree)!
		binding := Lexical.new(source.bodies[0])
		offset := text.last_index('local') or { panic('missing local') }
		b.measure_body(binding, offset, '${count}')
		build := Benchmark{int_max(1, b.iterations / 1000)}
		build.measure_body_build(parsed.tree, count.str())!
	}
	b.measure_shadowed_bodies()!
	b.measure_binding_regions()!
}

fn (b Benchmark) measure_shadowed_bodies() ! {
	for depth in [10, 1000] {
		content := 'fn f(seed int) {' + '{ x := seed\n'.repeat(depth) +
			'use(x)' + '}'.repeat(depth) + '}'
		parsed := Parse.file(Lexed.new(content))!
		mut registry := Registry.new(FileId(1))
		source := registry.source(parsed.tree)!
		binding := Lexical.new(source.bodies[0])
		offset := content.index('use(x)') or { panic('missing use') }
		b.measure_body(binding, offset + 4, 'shadowed/${depth}')
	}
}

fn (b Benchmark) measure_body(binding &Lexical, offset int, name string) {
	mut sampling := Sampling{ iterations: b.iterations }
	mut checksum := 0
	for sampling.next() {
		link := binding.definition_at(offset) or { panic('missing local') }
		checksum += link.target.selection.start
	}
	b.report('body-definition/${name}', sampling.elapsed[1..])
	println('body-definition/${name} checksum=${checksum}')
}

fn (b Benchmark) measure_body_build(tree &Tree, label string) ! {
	mut sampling := Sampling{ iterations: b.iterations }
	mut checksum := 0
	for sampling.next() {
		mut registry := Registry.new(FileId(1))
		source := registry.source(tree)!
		binding := Lexical.new(source.bodies[0])
		checksum += binding.source.body.locals.len
	}
	b.report('body-build/${label}', sampling.elapsed[1..])
	println('body-build/${label} checksum=${checksum}')
}

fn (b Benchmark) measure_binding_regions() ! {
	for depth in [10, 1000] {
		b.measure_binding_depth(depth)!
	}
}

fn (b Benchmark) measure_binding_depth(depth int) ! {
	capture := 'fn f(seed int) {' + 'call(fn [seed] () {'.repeat(depth) +
		'use(seed)' + '})'.repeat(depth) + '}'
	guard := 'fn f(seed int) {' + 'if x := fetch(seed) {'.repeat(depth) +
		'use(x)' + '} else { use(err) }'.repeat(depth) + '}'
	b.binding_region(capture, 'use(seed)', 'capture/${depth}')!
	b.binding_region(guard, 'use(x)', 'guard/${depth}')!
}

fn (b Benchmark) binding_region(content string, query string, name string) ! {
	parsed := Parse.file(Lexed.new(content))!
	mut registry := Registry.new(FileId(1))
	source := registry.source(parsed.tree)!
	binding := Lexical.new(source.bodies[0])
	offset := content.index(query) or { panic('missing query') }
	b.measure_body(binding, offset + 4, name)
	construction := Benchmark{int_max(1, b.iterations / 1000)}
	construction.measure_body_build(parsed.tree, name)!
}
