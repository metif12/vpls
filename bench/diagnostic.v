module main

import modules.server { Session }
import modules.testkit.editor { Client }
import modules.analysis { File }
import modules.lsp { FullDiagnosticReport }
import modules.rpc { Payload, Request, Response }
import modules.text { Snapshot }
import json2
import time

fn (b Benchmark) run_diagnostics() ! {
	source := 'fn sample() {\n'.repeat(2000)
	snapshot := Snapshot.new(source)!
	batch := Benchmark{int_max(1, b.iterations / 1000)}
	mut samples := []i64{len: 8}
	mut checksum := 0
	for sample in 0 .. samples.len {
		watch := time.new_stopwatch()
		checksum += batch.analyze_batch(snapshot)!
		samples[sample] = watch.elapsed().nanoseconds()
	}
	batch.report('diagnostic/cold-analysis', samples[1..])
	mut client := Client.start('utf-16')!
	open := '{"textDocument":{"uri":"untitled:bench","languageId":"v",' +
		'"version":1,"text":${json2.encode(source)}}}'
	client.notify('textDocument/didOpen', open)!
	params := '{"textDocument":{"uri":"untitled:bench"}}'
	response := client.request('textDocument/diagnostic', params)!
	payload := response.outcome as Payload
	report := payload.decode[FullDiagnosticReport]()!
	previous := '{"textDocument":{"uri":"untitled:bench"},' +
		'"previousResultId":${json2.encode(report.result_id)}}'
	full := lsp.DiagnosticParams{
		text_document: lsp.DocumentIdentifier{ uri: 'untitled:bench' }
	}
	unchanged := json2.decode[lsp.DiagnosticParams](previous)!
	id := rpc.Id(i32(1))
	full_request := Request{id, 'textDocument/diagnostic', Payload.from(full)}
	hit_request := Request{id, 'textDocument/diagnostic', Payload.from(unchanged)}
	batch.pull_sample(mut client.session, full_request, 'full')
	b.pull_sample(mut client.session, hit_request, 'unchanged')
	println('diagnostic bytes=${source.len}; items=${report.items.len}')
	println('diagnostic checksum=${checksum}')
}

fn (b Benchmark) pull_sample(mut s Session, request Request, name string) {
	mut samples := []i64{len: 8}
	mut checksum := 0
	for sample in 0 .. samples.len {
		watch := time.new_stopwatch()
		checksum += b.pull_batch(mut s, request)
		samples[sample] = watch.elapsed().nanoseconds()
	}
	b.report('diagnostic/cached-${name}+encode', samples[1..])
	println('diagnostic checksum=${checksum}; iterations=${b.iterations}')
}

fn (b Benchmark) analyze_batch(snapshot &Snapshot) !int {
	mut checksum := 0
	for _ in 0 .. b.iterations {
		file := File.new(snapshot)!
		checksum += file.syntax.diagnostics.len
	}
	return checksum
}

fn (b Benchmark) pull_batch(mut s Session, request Request) int {
	mut checksum := 0
	for _ in 0 .. b.iterations {
		response := s.handle(request) as Response
		checksum += response.encode().len
	}
	return checksum
}
