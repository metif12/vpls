module main

import modules.testkit.tokens { Highlights }
import time
import modules.project { Module }
import modules.analysis { Files, Project, Source }
import modules.hir { Registry, Span, Body }
import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import modules.syntax { Tree }
import modules.vfs { FileId, Store }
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
		parsed := EntryPoint.file.parse(Lexed.new(text))!
		mut registry := Registry{ file: FileId(1) }
		source := registry.source(parsed.tree)!
		body := source.bodies[0]
		offset := text.last_index('local') or { panic('missing local') }
		b.measure_body(body, offset, '${count}')
		build := b.scaled(1000)
		build.measure_body_build(parsed.tree, count.str())!
	}
	b.measure_shadowed_bodies()!
	b.measure_binding_regions()!
}

fn (b Benchmark) measure_shadowed_bodies() ! {
	for depth in [10, 1000] {
		content := 'fn f(seed int) {' + '{ x := seed\n'.repeat(depth) +
			'use(x)' + '}'.repeat(depth) + '}'
		parsed := EntryPoint.file.parse(Lexed.new(content))!
		mut registry := Registry{ file: FileId(1) }
		source := registry.source(parsed.tree)!
		body := source.bodies[0]
		offset := content.index('use(x)') or { panic('missing use') }
		b.measure_body(body, offset + 4, 'shadowed/${depth}')
	}
}

fn (b Benchmark) measure_body(binding &Body, offset int, name string) {
	mut sampling := Sampling{ batch: b }
	mut checksum := 0
	for sampling.next() {
		local := binding.definition_at(offset) or { panic('missing local') }
		checksum += local.link.target.selection.start
	}
	sampling.report('body-definition/${name}')
	println('body-definition/${name} checksum=${checksum}')
}

fn (b Benchmark) measure_body_build(tree &Tree, label string) ! {
	mut sampling := Sampling{ batch: b }
	mut checksum := 0
	for sampling.next() {
		mut registry := Registry{ file: FileId(1) }
		source := registry.source(tree)!
		body := source.bodies[0]
		checksum += body.locals.len
	}
	sampling.report('body-build/${label}')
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
	parsed := EntryPoint.file.parse(Lexed.new(content))!
	mut registry := Registry{ file: FileId(1) }
	source := registry.source(parsed.tree)!
	body := source.bodies[0]
	offset := content.index(query) or { panic('missing query') }
	b.measure_body(body, offset + 4, name)
	construction := b.scaled(1000)
	construction.measure_body_build(parsed.tree, name)!
}

fn (b Benchmark) run_body_prefix() ! {
	for count in [1, 64] {
		b.measure_body_prefix(count)!
	}
}

fn (b Benchmark) measure_body_prefix(count int) ! {
	mut declarations := []string{}
	for slot in 0 .. count {
		uses := 'use(local)\n'.repeat(1000 / count)
		declarations << 'fn item${slot}() { local := 1\n${uses}}'
	}
	content := declarations.join('\n')
	first := content.index('use(local)') or { panic('missing call') }
	point := first + 4
	mut samples := []i64{}
	for _ in 0 .. 32 {
		mut store := &Store{}
		id := store.open('untitled:reuse', 1, content)!
		view := store.view(id)!
		mut files := Files.new(store)
		source := files.source(view)!
		modules := [Module[Source]{'app', [source]}]
		snapshot := Project.new(view.revision, modules, none)!
		if snapshot.definition(id, point) == none {
			panic('missing local definition')
		}
		watch := time.new_stopwatch()
		result := Highlights.read(snapshot, id, Span{0, content.len})!
		samples << watch.elapsed().nanoseconds()
		if result.len <= count * 10 {
			panic('missing full highlights')
		}
	}
	Benchmark{1}.report('body-prefix/${count}/first-full', samples)
}
