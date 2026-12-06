module main

import modules.testkit.semantic
import modules.rpc { Codec, Request }
import modules.testkit.protocol { Client }
import modules.text { Snapshot }

fn (b Benchmark) run_folding() ! {
	unit := 'fn f(){\n' + ' call(value)\n'.repeat(100) + '}\n'
	source := unit.repeat(200)
	file := semantic.file(.file, Snapshot.new(source)!)!
	if file.syntax.diagnostics.len != 0 {
		panic('folding: benchmark expectation failed')
	}
	batch := b.scaled(100)
	mut sampling := Sampling{ batch: batch }
	mut checksum := 0
	for sampling.next() {
		checksum += file.folds()!.len
	}
	sampling.report('folding/cached-tree')
	input := '{"jsonrpc":"2.0","id":1,"method":"textDocument/foldingRange",' +
		'"params":{"textDocument":{"uri":"untitled:fold"}}}'
	request := Codec{}.decode(input)! as Request
	for line_only in [false, true] {
		options := '{"textDocument":{"foldingRange":' +
			'{"lineFoldingOnly":${line_only}}}}'
		mut client := Client.initialize(options)!
		client.open('untitled:fold', 1, source)!
		name := if line_only { 'folding/lines' } else { 'folding/characters' }
		batch.request_sample(mut client.session, request, name)
	}
	println('folding bytes=${source.len}; folds=${file.folds()!.len}')
	println('folding checksum=${checksum}; iterations=${batch.iterations}')
}
