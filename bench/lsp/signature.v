module main

import modules.analysis { Project, Source }
import modules.lsp { SignatureOptions }
import modules.project { Module }
import modules.vfs { Store }

fn (b Benchmark) run_signature_help(size int) ! {
	b.signature_help_size(size)!
	b.signature_parameters(size)!
}

fn (b Benchmark) signature_parameters(size int) ! {
	mut parameters := []string{cap: size}
	for index in 0 .. size {
		parameters << 'p${index} int'
	}
	content := 'fn target(/* 中😀 */' + parameters.join(', ') +
		') {}\nfn f() { target(1) }'
	mut store := &Store{}
	id := store.open('untitled:wide-signature', 1, content)!
	view := store.view(id)!
	mut registry := analysis.Files.new(store)
	source := registry.source(view)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs, none)!
	point := content.last_index('1)') or { panic('missing argument') }
	site := source.call(point) or { panic('missing call') }
	help := snapshot.signature(site) or { panic('missing call') }
	options := SignatureOptions{}
	mut sampling := Sampling{ batch: b }
	mut checksum := u64(0)
	for sampling.next() {
		report := options.report(help)
		checksum += u64(report.signatures[0].parameters.len)
	}
	sampling.report('signature/${size}/offsets')
	println('signature/${size}/offsets checksum=${checksum}')
	sampling = Sampling{ batch: b }
	checksum = 0
	for sampling.next() {
		report := SignatureOptions{}.report(help)
		checksum += u64(report.signatures[0].parameters.len)
	}
	sampling.report('signature/${size}/strings')
	println('signature/${size}/strings checksum=${checksum}')
}

fn (b Benchmark) signature_help_size(size int) ! {
	mut declarations := []string{cap: size}
	for index in 0 .. size {
		declarations << 'fn read_${index}(a int, b string) {}'
	}
	content := declarations.join('\n') +
		'\nfn f() { read_${size - 1}(1, "中😀") }'
	mut store := &Store{}
	id := store.open('untitled:signature-bench', 1, content)!
	view := store.view(id)!
	mut registry := analysis.Files.new(store)
	source := registry.source(view)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs, none)!
	point := content.last_index('"中😀"') or { panic('missing argument') }
	mut sampling := Sampling{ batch: b }
	mut checksum := u64(0)
	for sampling.next() {
		site := source.call(point) or { panic('missing call') }
		help := snapshot.signature(site) or { panic('missing call') }
		active := help.active or { panic('missing active parameter') }
		checksum += u64(active) + u64(help.parameters.len)
	}
	sampling.report('signature/${size}/query')
	println('signature/${size}/query checksum=${checksum}')
	site := source.call(point) or { panic('missing call') }
	help := snapshot.signature(site) or { panic('missing call') }
	options := SignatureOptions{ offsets: true }
	sampling = Sampling{ batch: b }
	for sampling.next() {
		report := options.report(help)
		checksum += u64(report.signatures[0].label.len)
	}
	sampling.report('signature/${size}/report')
	println('signature/${size}/report checksum=${checksum}')
}
