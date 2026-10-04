module main

import modules.analysis { File }
import modules.testkit.protocol { Client }
import modules.text { Snapshot }
import modules.lsp { DocumentIdentifier, DocumentSymbolParams }
import modules.rpc { Id, Payload, Request }
import json2

fn (b Benchmark) run_symbols() ! {
	member := 'struct Item { x int\n y int }\n'
	body := 'fn f() {\n' + ' local := 1\n'.repeat(100) + '}\n'
	source := (member + body).repeat(200)
	file := File.new(Snapshot.new(source)!)!
	batch := Benchmark{int_max(1, b.iterations / 100)}
	mut sampling := Sampling{ iterations: batch.iterations }
	mut checksum := 0
	for sampling.next() {
		checksum += file.symbols().len
	}
	batch.report('symbols/extract-cached-tree', sampling.elapsed[1..])
	identifier := DocumentIdentifier{ uri: 'untitled:bench' }
	params := Payload.from(DocumentSymbolParams{ text_document: identifier })
	request := Request{Id(i32(1)), 'textDocument/documentSymbol', params}
	capabilities := '{"textDocument":{"documentSymbol":{' +
		'"hierarchicalDocumentSymbolSupport":\${hierarchical}}}}'
	open := '{"textDocument":{"uri":"untitled:bench","languageId":"v",' +
		'"version":1,"text":${json2.encode(source)}}}'
	for hierarchical in [false, true] {
		options := capabilities.replace('\${hierarchical}', hierarchical.str())
		mut client := Client.initialize(options)!
		client.notify('textDocument/didOpen', open)!
		format := if hierarchical { 'hierarchical' } else { 'flat' }
		batch.request_sample(mut client.session, request, 'symbols/${format}')
	}
	println('symbols bytes=${source.len}; items=${file.symbols().len}')
	println('symbols checksum=${checksum}; iterations=${batch.iterations}')
}
