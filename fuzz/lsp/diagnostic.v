module main

import modules.server { Silent }
import modules.testkit.editor { Client }
import modules.testkit.diagnostics { Model }
import modules.lsp { FullDiagnosticReport, UnchangedDiagnosticReport }
import modules.rpc { Payload }
import modules.text { Edit, Encoding, Range }
import modules.testkit.textmodel { TextModel }
import json2
import rand

const diagnostic_edit_steps = 4

fn Campaign.diagnostic_edits() ! {
	names := ['utf-8', 'utf-16', 'utf-32']
	encodings := [Encoding.utf8, .utf16, .utf32]
	index := rand.intn(names.len)!
	encoding := encodings[index]
	mut client := Client.start(names[index])!
	mut source := "fn f() {\r\n println('中😀')\r\n}"
	open := '{"textDocument":{"uri":"untitled:fuzz","languageId":"v",' +
		'"version":1,"text":${json2.encode(source)}}}'
	assert client.notify('textDocument/didOpen', open)! is Silent
	fragments := ['', '§', '😀', '\r', '\n', '\r\n', '}', ')', '/*', "'", 'fn ']
	params := '{"textDocument":{"uri":"untitled:fuzz"}}'
	for version in 2 .. diagnostic_edit_steps + 2 {
		model := TextModel{source}
		boundaries := model.boundaries(encoding)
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
		report := payload.decode[FullDiagnosticReport]()!
		expected := Model{source, encoding}
		expected.verify(report)!
		previous := '{"textDocument":{"uri":"untitled:fuzz"},' +
			'"previousResultId":${json2.encode(report.result_id)}}'
		repeated := client.request('textDocument/diagnostic', previous)!
		cached := repeated.outcome as Payload
		unchanged := cached.decode[UnchangedDiagnosticReport]()!
		assert unchanged.kind == 'unchanged'
		assert unchanged.result_id == report.result_id
	}
}
