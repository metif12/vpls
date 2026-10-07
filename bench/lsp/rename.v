module main

import modules.lexer { Identifier }
import modules.lsp { WorkspaceEdit }
import modules.rpc { Codec, Payload, Request, Response }
import modules.testkit.protocol { Client }
import modules.testkit.semantic { RenameModel }
import strings

fn (b Benchmark) run_rename() ! {
	batch := Benchmark{int_max(1, b.iterations / 100)}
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
	model := RenameModel.new(content)!
	name := Identifier.new('renamed')!
	mut sampling := Sampling{ iterations: b.iterations }
	mut checksum := u64(0)
	for sampling.next() {
		target := model.project.prepare_rename(model.id, 5, model.file)!
		checksum += u64(target.edits(name)!.len())
	}
	label := 'rename/${size}/plan'
	b.report(label, sampling.elapsed[1..])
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
	assert report.document_changes[0].edits.len == size + 2
	b.request_sample(mut client.session, request, 'rename/${size}/request')
}
