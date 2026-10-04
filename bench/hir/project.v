module main

import json2
import modules.project { Membership, Module }
import modules.analysis { File, Project, Source }
import modules.hir { Registry }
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
	client.session.set_modules(Membership.new(modules)!)
	lib_view := client.store.view(lib)!
	app_view := client.store.view(app)!
	mut lib_registry := Registry.new(lib)
	mut app_registry := Registry.new(app)
	library := File.new(lib_view.text)!.source(lib_view, mut lib_registry)!
	source := File.new(app_view.text)!.source(app_view, mut app_registry)!
	inputs := [
		Module[Source]{'lib', [library]},
		Module[Source]{'app', [source]},
	]
	construction := Benchmark{int_max(1, b.iterations / 100)}
	construction.measure_project(inputs, app_view.revision, size)!
	snapshot := Project.new(app_view.revision, inputs)!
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
	mut sampling := Sampling{ iterations: b.iterations }
	mut checksum := u64(0)
	for sampling.next() {
		snapshot := Project.new(revision, inputs)!
		checksum += snapshot.revision
	}
	b.report('project/${size}/assemble', sampling.elapsed[1..])
	println('project/${size}/assemble checksum=${checksum}')
}

fn (b Benchmark) measure_definition(snapshot &Project, file FileId,
	offset int, size int) {
	mut sampling := Sampling{ iterations: b.iterations }
	mut checksum := 0
	for sampling.next() {
		link := snapshot.definition(file, offset) or { continue }
		checksum += link.target.selection.end
	}
	b.report('project/${size}/definition', sampling.elapsed[1..])
	println('project/${size}/definition checksum=${checksum}')
}
