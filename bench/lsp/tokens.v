module main

import modules.testkit.tokens { Highlights, TokenModel, SemanticTokens }
import json2
import modules.analysis { Project, Source }
import modules.hir { Span }
import modules.lsp { SemanticCapabilities }
import modules.project { Module }
import modules.vfs { Store }
import modules.text

fn (b Benchmark) run_semantic_tokens() ! {
	for size in [10, 1000] {
		b.token_size(size)!
		b.token_coordinates(size)!
	}
	b.unicode_coordinates(.utf8)!
	b.unicode_coordinates(.utf16)!
	b.unicode_coordinates(.utf32)!
	b.run_sparse_cursor()!
}

fn (b Benchmark) token_size(size int) ! {
	content := 'const value = 3\nfn f() { /* 中😀 */ ' +
		'use(value) '.repeat(size) + '}'
	mut store := &Store{}
	id := store.open('untitled:tokens', 1, content)!
	view := store.view(id)!

	mut registry := analysis.Files.new(store)
	source := registry.source(view)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs, none)!
	range := Span{0, content.len}
	capability := '{"requests":{"full":{"delta":true}},' +
		'"tokenTypes":["variable","function","keyword","comment","number"],' +
		'"tokenModifiers":["declaration","readonly"],"formats":["relative"]}'
	input := json2.decode_standard[SemanticCapabilities](capability)!
	options := input.options()!
	highlights := Highlights.read(snapshot, id, range)!
	model := TokenModel{view.text, .utf16}
	data := model.encode(options, highlights)!
	mut sampling := Sampling{ batch: b }
	mut checksum := u64(0)
	for sampling.next() {
		checksum += u64(Highlights.read(snapshot, id, range)!.len)
	}
	sampling.report('tokens/${size}/classify')
	println('tokens/${size}/classify checksum=${checksum}')
	sampling = Sampling{ batch: b }
	for sampling.next() {
		encoded := model.render(options, highlights)!
		checksum += u64(encoded.text.len)
	}
	sampling.report('tokens/${size}/encode-json')
	println('tokens/${size}/encode-json checksum=${checksum}')
	mut updated := data.clone()
	updated[2]++
	before := SemanticTokens.pack(data)
	after := SemanticTokens.pack(updated)
	sampling = Sampling{ batch: b }
	for sampling.next() {
		checksum += u64(after.delta('new', before).to_json().len)
	}
	sampling.report('tokens/${size}/encode-delta')
	println('tokens/${size}/encode-delta checksum=${checksum}')
}

fn (b Benchmark) token_coordinates(size int) ! {
	content := '/* 中😀 */ ' + 'value '.repeat(size)
	snapshot := text.Snapshot.new(content)!
	start := content.index('value') or { panic('value') }
	mut sampling := Sampling{ batch: b }
	mut checksum := u64(0)
	for sampling.next() {
		mut cursor := snapshot.cursor(.utf16)
		for index in 0 .. size {
			point := cursor.advance(start + index * 6)!
			checksum += u64(point.character)
		}
	}
	sampling.report('coordinates/${size}/cursor')
	println('coordinates/${size}/cursor checksum=${checksum}')
	sampling = Sampling{ batch: b }
	checksum = 0
	for sampling.next() {
		for index in 0 .. size {
			point := snapshot.position(start + index * 6, .utf16)!
			checksum += u64(point.character)
		}
	}
	sampling.report('coordinates/${size}/random')
	println('coordinates/${size}/random checksum=${checksum}')
}

fn (b Benchmark) unicode_coordinates(encoding text.Encoding) ! {
	count := 1000
	content := '中😀'.repeat(count)
	snapshot := text.Snapshot.new(content)!
	batch := b.scaled(10)
	width := match encoding {
		.utf8 { 7 }
		.utf16 { 3 }
		.utf32 { 2 }
	}
	mut sampling := Sampling{ batch: batch }
	mut checksum := u64(0)
	for sampling.next() {
		for index in 0 .. count {
			point := snapshot.position(index * 7, encoding)!
			checksum += u64(point.character)
		}
	}
	expected := u64(count * (count - 1) / 2 * width)
	total := expected * u64(batch.iterations) * samples_per_run
	if checksum != total { panic('Unicode coordinate mismatch') }
	sampling.report('coordinates/dense/${encoding}')
	println('coordinates/dense/${encoding} checksum=${checksum}')
}

fn (b Benchmark) run_sparse_cursor() ! {
	line := 'fn use(value int) { /* 中😀 */ }\r\n'
	for size in [10, 10000] {
		b.sparse_cursor(size, line)!
	}
}

fn (b Benchmark) sparse_cursor(size int, line string) ! {
	snapshot := text.Snapshot.new(line.repeat(size))!
	rows := [0, size / 2, size - 1]
	mut sampling := Sampling{ batch: b }
	mut checksum := u64(0)
	mut valid := true
	for sampling.next() {
		mut cursor := snapshot.cursor(.utf16)
		for row in rows {
			point := cursor.advance(row * line.len + 1)!
			valid = valid && point == text.Position{row, 1}
			checksum += u64(point.line + point.character)
		}
	}
	if !valid { panic('incorrect sparse coordinate') }
	sampling.report('coordinates/${size}/sparse')
	println('coordinates/${size}/sparse checksum=${checksum}')
}
