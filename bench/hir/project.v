module main

import json2
import modules.project { Module }
import modules.analysis { Project, Source }
import modules.rpc { Codec, Request }
import modules.testkit.protocol { Client }
import modules.vfs { FileId }

fn (b Benchmark) run_projects() ! {
	for size in [1, 1000] {
		b.project(size)!
	}
}

fn (b Benchmark) project(size int) ! {
	caps := '{"textDocument":{"definition":{"linkSupport":true}}}'
	mut client := Client.initialize(caps)!
	lib := client.store.set_disk('file:///lib.v', 'pub struct Item {}')!
	content := 'import lib\n' + 'fn f[T](x T) lib.Item {}\n'.repeat(size)
	app := client.store.open('untitled:app', 1, content)!
	modules := [
		Module[FileId]{'lib', [lib]},
		Module[FileId]{'app', [app]},
	]
	client.modules(modules)
	lib_view := client.store.view(lib)!
	app_view := client.store.view(app)!
	mut lib_registry := analysis.Files.new(client.store)
	mut app_registry := analysis.Files.new(client.store)
	library := lib_registry.source(lib_view)!
	source := app_registry.source(app_view)!
	inputs := [
		Module[Source]{'lib', [library]},
		Module[Source]{'app', [source]},
	]
	construction := b.scaled(100)
	construction.measure_project(inputs, app_view.revision, size)!
	snapshot := Project.new(app_view.revision, inputs, none)!
	offset := content.last_index('Item') or { panic('missing type') }
	b.measure_definition(snapshot, app, offset, size)
	point := app_view.text.position(offset, .utf16)!
	params := '{"textDocument":{"uri":"untitled:app"},' +
		'"position":${json2.encode(point)}}'
	packet := '{"jsonrpc":"2.0","id":1,"method":' +
		'"textDocument/definition","params":${params}}'
	request := Codec{}.decode(packet)! as Request
	b.request_sample(mut client.session, request, 'definition/${size}')
}

fn (b Benchmark) measure_project(inputs []Module[Source], revision u64,
	size int) ! {
	mut sampling := Sampling{ batch: b }
	mut checksum := u64(0)
	for sampling.next() {
		snapshot := Project.new(revision, inputs, none)!
		checksum += snapshot.revision
	}
	sampling.report('project/${size}/assemble')
	println('project/${size}/assemble checksum=${checksum}')
}

fn (b Benchmark) measure_definition(snapshot &Project, file FileId,
	offset int, size int) {
	mut sampling := Sampling{ batch: b }
	mut checksum := 0
	for sampling.next() {
		link := snapshot.definition(file, offset) or { continue }
		checksum += link.target.selection.end
	}
	sampling.report('project/${size}/definition')
	println('project/${size}/definition checksum=${checksum}')
}
