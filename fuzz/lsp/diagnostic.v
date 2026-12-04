module main

import modules.server { Silent }
import modules.lsp { DiagnosticReport }
import modules.rpc { Payload }
import modules.testkit.protocol { Client, DiagnosticModel }
import modules.testkit.text as textkit { TextModel }
import modules.text { Edit, Range }
import json2
import os
import rand

const diagnostic_edit_steps = 4

fn Campaign.diagnostic_edits() ! {
	encoding := rand.element(position_encodings)!
	mut client := Client.start(encoding.wire)!
	mut source := "fn f() {\r\n println('中😀')\r\n}"
	open := '{"textDocument":{"uri":"untitled:fuzz","languageId":"v",' +
		'"version":1,"text":${json2.encode(source)}}}'
	assert client.notify('textDocument/didOpen', open)! is Silent
	fragments := ['', '§', '😀', '\r', '\n', '\r\n', '}', ')', '/*', "'", 'fn ']
	params := '{"textDocument":{"uri":"untitled:fuzz"}}'
	for version in 2 .. diagnostic_edit_steps + 2 {
		model := TextModel{source}
		boundaries := model.boundaries(encoding.units)
		first := rand.intn(boundaries.len)!
		last := first + rand.intn(boundaries.len - first)!
		start := boundaries[first]
		end := boundaries[last]
		inserted := fragments[rand.intn(fragments.len)!]
		edit := Edit{Range{start.position, end.position}, inserted}
		changes := json2.encode([edit])
		change := '{"textDocument":{"uri":"untitled:fuzz",' +
			'"version":${version}},"contentChanges":${changes}}'
		assert client.notify('textDocument/didChange', change)! is Silent
		source = source[..start.offset] + inserted + source[end.offset..]
		response := client.request('textDocument/diagnostic', params)!
		payload := response.outcome as Payload
		report := payload.decode[DiagnosticReport]()!
		expected := DiagnosticModel{source, encoding.units}
		expected.verify(report)!
		previous := '{"textDocument":{"uri":"untitled:fuzz"},' +
			'"previousResultId":${json2.encode(report.result_id)}}'
		repeated := client.request('textDocument/diagnostic', previous)!
		cached := repeated.outcome as Payload
		unchanged := cached.decode[DiagnosticReport]()!
		assert unchanged.kind == .unchanged
		assert unchanged.result_id == report.result_id
	}
}

fn (paths Corpus) diagnostics() ! {
	mut client := Client.start('utf-16')!
	mut count := 0
	for path in paths {
		source := os.read_file(path)!
		client.store.set_disk('untitled:corpus', source)!
		params := '{"textDocument":{"uri":"untitled:corpus"}}'
		response := client.request('textDocument/diagnostic', params)!
		payload := response.outcome as Payload
		report := payload.decode[DiagnosticReport]()!
		model := DiagnosticModel{source, .utf16}
		model.verify(report)!
		items := report.items or { return error('expected diagnostics') }
		count += items.len
		println('file\t${path}\t${source.len}\t${items.len}')
	}
	println('files=${paths.len}; diagnostics=${count}')
}
