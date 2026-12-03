module main

import modules.lexer { Identifier }
import modules.lsp { WorkspaceEdit }
import modules.rpc { Codec, Payload, Request, Response }
import modules.testkit.protocol { Client }
import modules.testkit.semantic { LocalModel }
import strings

fn (b Benchmark) run_rename() ! {
	batch := b.scaled(100)
	for size in [10, 1000] {
		batch.rename_size(size)!
	}
}

fn (b Benchmark) rename_size(size int) ! {
	mut builder := strings.new_builder(size * 32)
	builder.write_string('fn f(value int) {\n')
	for slot in 0 .. size {
		builder.write_string('local${slot} := value\n')
	}
	builder.write_string('use(value)\n}')
	content := builder.str()
	model := LocalModel.new(content)!
	source := model.project.source(model.id) or {
		return error('missing source')
	}
	name := Identifier.new('renamed')!
	mut sampling := Sampling{ batch: b }
	mut checksum := u64(0)
	for sampling.next() {
		binding := source.local(5) or { return error('missing local') }
		target := binding.prepare_rename(model.file)!
		checksum += u64(target.edits(name)!.len)
	}
	label := 'rename/${size}/plan'
	sampling.report(label)
	println('${label} checksum=${checksum}')
	capabilities := '{"workspace":' +
		'{"workspaceEdit":{"documentChanges":true}}}'
	mut client := Client.initialize(capabilities)!
	client.store.open('untitled:rename-bench', 1, content)!
	params := '{"textDocument":{"uri":"untitled:rename-bench"},' +
		'"position":{"line":0,"character":5},"newName":"renamed"}'
	packet := '{"jsonrpc":"2.0","id":1,"method":"textDocument/rename",' +
		'"params":${params}}'
	request := Codec{}.decode(packet)! as Request
	response := client.session.handle(request) as Response
	report := (response.outcome as Payload).decode[WorkspaceEdit]()!
	if report.document_changes[0].edits.len != size + 2 {
		panic('rename: benchmark expectation failed')
	}
	b.request_sample(mut client.session, request, 'rename/${size}/request')
}
