module main

import json2
import modules.analysis { File, Project, Source }
import modules.hir { Registry, Span }
import modules.lsp { SemanticCapabilities, TokenDelta }
import modules.project { Module }
import modules.vfs { Store }
import modules.text

fn (b Benchmark) run_semantic_tokens() ! {
	for size in [10, 1000] {
		b.token_size(size)!
		b.token_coordinates(size)!
	}
}

fn (b Benchmark) token_size(size int) ! {
	content := 'const value = 3\nfn f() { /* 中😀 */ ' +
		'use(value) '.repeat(size) + '}'
	mut store := Store.new()
	id := store.open('untitled:tokens', 1, content)!
	view := store.view(id)!
	file := File.new(view.text)!
	mut registry := Registry.new(id)
	source := file.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs)!
	range := Span{0, content.len}
	capability := '{"requests":{"full":{"delta":true}},' +
		'"tokenTypes":["variable","function","keyword","comment","number"],' +
		'"tokenModifiers":["declaration","readonly"],"formats":["relative"]}'
	options := json2.decode[SemanticCapabilities](capability)!.options()!
	highlights := snapshot.highlights(id, file, range)!
	data := options.encode(highlights, view.text, .utf16)!
	mut sampling := Sampling{ iterations: b.iterations }
	mut checksum := u64(0)
	for sampling.next() {
		checksum += u64(snapshot.highlights(id, file, range)!.len)
	}
	b.report('tokens/${size}/classify', sampling.elapsed[1..])
	println('tokens/${size}/classify checksum=${checksum}')
	sampling = Sampling{ iterations: b.iterations }
	for sampling.next() {
		encoded := options.encode(highlights, view.text, .utf16)!
		checksum += u64(encoded.len)
	}
	b.report('tokens/${size}/encode', sampling.elapsed[1..])
	println('tokens/${size}/encode checksum=${checksum}')
	mut updated := data.clone()
	updated[2]++
	sampling = Sampling{ iterations: b.iterations }
	for sampling.next() {
		checksum += u64(TokenDelta.between('new', data, updated).edits.len)
	}
	b.report('tokens/${size}/delta', sampling.elapsed[1..])
	println('tokens/${size}/delta checksum=${checksum}')
}

fn (b Benchmark) token_coordinates(size int) ! {
	content := '/* 中😀 */ ' + 'value '.repeat(size)
	snapshot := text.Snapshot.new(content)!
	start := content.index('value') or { panic('value') }
	mut sampling := Sampling{ iterations: b.iterations }
	mut checksum := u64(0)
	for sampling.next() {
		mut cursor := snapshot.cursor(.utf16)
		for index in 0 .. size {
			point := cursor.advance(start + index * 6)!
			checksum += u64(point.character)
		}
	}
	b.report('coordinates/${size}/cursor', sampling.elapsed[1..])
	println('coordinates/${size}/cursor checksum=${checksum}')
	sampling = Sampling{ iterations: b.iterations }
	checksum = 0
	for sampling.next() {
		for index in 0 .. size {
			point := snapshot.position(start + index * 6, .utf16)!
			checksum += u64(point.character)
		}
	}
	b.report('coordinates/${size}/random', sampling.elapsed[1..])
	println('coordinates/${size}/random checksum=${checksum}')
}
