module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.lsp { LabelOffsets, SignatureOptions }
import modules.project { Module }
import modules.vfs { Store }

fn (b Benchmark) run_signature_help() ! {
	for size in [10, 1000] {
		b.signature_help_size(size)!
		b.signature_parameters(size)!
	}
}

fn (b Benchmark) signature_parameters(size int) ! {
	mut parameters := []string{cap: size}
	for index in 0 .. size {
		parameters << 'p${index} int'
	}
	content := 'fn target(/* 中😀 */' + parameters.join(', ') +
		') {}\nfn f() { target(1) }'
	mut store := Store.new()
	id := store.open('untitled:wide-signature', 1, content)!
	view := store.view(id)!
	file := File.new(view.text)!
	mut registry := Registry.new(id)
	source := file.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs)!
	point := content.last_index('1)') or { panic('missing argument') }
	call := snapshot.call(id, file, point) or { panic('missing call') }
	help := call.signature(file)!
	options := SignatureOptions{}
	mut sampling := Sampling{ iterations: b.iterations }
	mut checksum := u64(0)
	for sampling.next() {
		report := options.report[LabelOffsets](help)
		checksum += u64(report.signatures[0].parameters.len)
	}
	b.report('signature/${size}/offsets', sampling.elapsed[1..])
	println('signature/${size}/offsets checksum=${checksum}')
	sampling = Sampling{ iterations: b.iterations }
	checksum = 0
	for sampling.next() {
		report := options.report[string](help)
		checksum += u64(report.signatures[0].parameters.len)
	}
	b.report('signature/${size}/strings', sampling.elapsed[1..])
	println('signature/${size}/strings checksum=${checksum}')
}

fn (b Benchmark) signature_help_size(size int) ! {
	mut declarations := []string{cap: size}
	for index in 0 .. size {
		declarations << 'fn read_${index}(a int, b string) {}'
	}
	content := declarations.join('\n') +
		'\nfn f() { read_${size - 1}(1, "中😀") }'
	mut store := Store.new()
	id := store.open('untitled:signature-bench', 1, content)!
	view := store.view(id)!
	file := File.new(view.text)!
	mut registry := Registry.new(id)
	source := file.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs)!
	point := content.last_index('"中😀"') or { panic('missing argument') }
	mut sampling := Sampling{ iterations: b.iterations }
	mut checksum := u64(0)
	for sampling.next() {
		call := snapshot.call(id, file, point) or { panic('missing call') }
		help := call.signature(file)!
		checksum += u64(help.active + help.parameters.len)
	}
	b.report('signature/${size}/query', sampling.elapsed[1..])
	println('signature/${size}/query checksum=${checksum}')
	call := snapshot.call(id, file, point) or { panic('missing call') }
	help := call.signature(file)!
	options := SignatureOptions{ offsets: true }
	sampling = Sampling{ iterations: b.iterations }
	for sampling.next() {
		report := options.report[LabelOffsets](help)
		checksum += u64(report.signatures[0].label.len)
	}
	b.report('signature/${size}/report', sampling.elapsed[1..])
	println('signature/${size}/report checksum=${checksum}')
}
