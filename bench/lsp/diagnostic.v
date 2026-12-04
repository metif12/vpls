module main

import modules.testkit.semantic
import modules.lsp { DiagnosticReport }
import modules.rpc { Payload, Request }
import modules.testkit.protocol { Client }
import modules.text { Snapshot }
import json2

fn (b Benchmark) run_diagnostics() ! {
	source := 'fn sample() {\n'.repeat(2000)
	snapshot := Snapshot.new(source)!
	batch := b.scaled(1000)
	mut sampling := Sampling{ batch: batch }
	mut checksum := 0
	for sampling.next() {
		file := semantic.file(.file, snapshot)!
		checksum += file.syntax.diagnostics.len
	}
	sampling.report('diagnostic/cold-analysis')
	mut client := Client.start('utf-16')!
	open := '{"textDocument":{"uri":"untitled:bench","languageId":"v",' +
		'"version":1,"text":${json2.encode(source)}}}'
	client.notify('textDocument/didOpen', open)!
	params := '{"textDocument":{"uri":"untitled:bench"}}'
	response := client.request('textDocument/diagnostic', params)!
	payload := response.outcome as Payload
	report := payload.decode[DiagnosticReport]()!
	previous := '{"textDocument":{"uri":"untitled:bench"},' +
		'"previousResultId":${json2.encode(report.result_id)}}'
	full := lsp.DiagnosticParams{
		text_document: lsp.DocumentIdentifier{ uri: 'untitled:bench' }
	}
	unchanged := json2.decode[lsp.DiagnosticParams](previous)!
	id := rpc.Id(i32(1))
	full_request := Request{id, 'textDocument/diagnostic', Payload.from(full)}
	parameters := Payload.from(unchanged)
	hit_request := Request{id, 'textDocument/diagnostic', parameters}
	batch.request_sample(mut client.session, full_request, 'diagnostic/full')
	b.request_sample(mut client.session, hit_request, 'diagnostic/unchanged')
	items := report.items or { return error('expected diagnostics') }
	println('diagnostic bytes=${source.len}; items=${items.len}')
	println('diagnostic checksum=${checksum}')
}
