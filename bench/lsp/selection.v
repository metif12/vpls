module main

import modules.testkit.semantic
import modules.analysis { File }
import modules.rpc { Codec, Request }
import modules.testkit.protocol { Client }
import modules.text { Snapshot }
import json2

fn (b Benchmark) run_selections() ! {
	unit := 'fn f(){consume(value+1)}\n'
	source := unit.repeat(2000)
	file := semantic.file(.file, Snapshot.new(source)!)!
	if file.syntax.diagnostics.len != 0 {
		panic('selection: benchmark expectation failed')
	}
	batch := b.scaled(100)
	for count in [1, 128] {
		offsets := []int{len: count, init: (1999 - index * 15) * unit.len + 15}
		batch.selection_sample(file, offsets)!
	}
	println('selection bytes=${source.len}; declarations=2000')
}

fn (b Benchmark) selection_sample(file &File, offsets []int) ! {
	mut sampling := Sampling{ batch: b }
	mut checksum := 0
	for sampling.next() {
		selected := file.selections(offsets)!
		checksum += selected.ranges.len
	}
	name := 'selection/${offsets.len}'
	sampling.report('${name}/cached-tree')
	println('selection checksum=${checksum}; iterations=${b.iterations}')
	mut client := Client.start('utf-16')!
	open := '{"textDocument":{"uri":"untitled:selection","languageId":"v",' +
		'"version":1,"text":${json2.encode(file.text.content)}}}'
	client.notify('textDocument/didOpen', open)!
	positions := offsets.map(file.text.position(it, .utf16)!)
	params := '{"textDocument":{"uri":"untitled:selection"},' +
		'"positions":${json2.encode(positions)}}'
	input := '{"jsonrpc":"2.0","id":1,' +
		'"method":"textDocument/selectionRange","params":${params}}'
	request := Codec{}.decode(input)! as Request
	b.request_sample(mut client.session, request, name)
}
