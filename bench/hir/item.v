module main

import modules.lexer { Lexed }
import modules.parser { EntryPoint, ParseBuffer }
import time
import modules.hir { Registry, Surface }
import modules.vfs { FileId }

fn (b Benchmark) run_items() ! {
	body := '{\n' + ' call(value)\n'.repeat(100) + '}\n'
	mut parts := []string{cap: 200}
	for index in 0 .. 200 {
		parts << 'fn f${index}(value int) int ' + body
	}
	source := parts.join('')
	file := EntryPoint.file.parse(Lexed.new(source))!
	if file.diagnostics.len != 0 {
		panic('item: benchmark expectation failed')
	}
	batch := b.scaled(100)
	mut sampling := Sampling{ batch: batch }
	mut checksum := 0
	for sampling.next() {
		checksum += Surface.lower(file.tree).items.len
	}
	sampling.report('items/cached-tree')
	mut registry := Registry{ file: FileId(0) }
	mut matching := Sampling{ batch: batch }
	for matching.next() {
		checksum += registry.revise(file.tree).surface.items.len
	}
	matching.report('items/reused-tree')
	println('items bytes=${source.len}; declarations=200; checksum=${checksum}')
}

fn (_ Benchmark) run_coverage() ! {
	mut declarations := []string{}
	for slot in 0 .. 2000 {
		declarations << 'fn f${slot}() int { return ${slot} }'
	}
	text := declarations.join('\n')
	mut buffer := ParseBuffer{}
	first := buffer.source(text, .declarations)!
	before := Surface.lower(first.tree)
	edits := {
		'body':  text.replace_once('return 0', 'return 1')
		'width': text.replace_once('return 0', 'return 12345')
		'name':  text.replace_once('f0()', 'changed0()')
	}
	for name, edited in edits {
		parsed := buffer.revise(first, edited)!
		mut samples := []i64{}
		mut valid := true
		for _ in 0 .. 32 {
			watch := time.new_stopwatch()
			surface := before.revise(first.tree, parsed.tree)
			samples << watch.elapsed().nanoseconds()
			last := surface.origins[before.items.len - 1]
			complete := surface.items.len == before.items.len
			valid = valid && complete && last.range.end == edited.len
		}
		if !valid { panic('incorrect revised surface') }
		Latency.report('surface/2000/first-${name}', samples)
	}
}
