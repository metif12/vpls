module main

import modules.analysis { File }
import modules.rpc { Codec, Request }
import modules.testkit.protocol { Client }
import modules.text { Snapshot }
import json2

fn (b Benchmark) run_folding() ! {
	unit := 'fn f(){\n' + ' call(value)\n'.repeat(100) + '}\n'
	source := unit.repeat(200)
	file := File.new(Snapshot.new(source)!)!
	assert file.syntax.diagnostics.len == 0
	batch := Benchmark{int_max(1, b.iterations / 100)}
	mut sampling := Sampling{ iterations: batch.iterations }
	mut checksum := 0
	for sampling.next() {
		checksum += file.folds()!.len
	}
	batch.report('folding/cached-tree', sampling.elapsed[1..])
	open := '{"textDocument":{"uri":"untitled:fold","languageId":"v",' +
		'"version":1,"text":${json2.encode(source)}}}'
	input := '{"jsonrpc":"2.0","id":1,"method":"textDocument/foldingRange",' +
		'"params":{"textDocument":{"uri":"untitled:fold"}}}'
	request := Codec{}.decode(input)! as Request
	for line_only in [false, true] {
		options := '{"textDocument":{"foldingRange":' +
			'{"lineFoldingOnly":${line_only}}}}'
		mut client := Client.initialize(options)!
		client.notify('textDocument/didOpen', open)!
		name := if line_only { 'folding/lines' } else { 'folding/characters' }
		batch.request_sample(mut client.session, request, name)
	}
	println('folding bytes=${source.len}; folds=${file.folds()!.len}')
	println('folding checksum=${checksum}; iterations=${batch.iterations}')
}
