module main

import modules.server { Silent }
import modules.analysis { File }
import modules.testkit.editor { Client }
import modules.testkit.symbolmodel { Expected, Model }
import modules.rpc { Payload }
import modules.text { Encoding, Snapshot }
import json2
import rand

fn Campaign.document_symbols() ! {
	names := ['utf-8', 'utf-16', 'utf-32']
	encodings := [Encoding.utf8, .utf16, .utf32]
	encoding := rand.intn(names.len)!
	hierarchical := rand.intn(2)! == 0
	capabilities := '{"general":{"positionEncodings":' +
		'["${names[encoding]}"]},"textDocument":{"documentSymbol":{' +
		'"hierarchicalDocumentSymbolSupport":${hierarchical}}}}'
	mut client := Client.initialize(capabilities)!
	newline := ['\n', '\r', '\r\n'][rand.intn(3)!]
	depth := rand.intn(8)!
	mut source := 'struct Root {${newline}'
	mut expected := [Expected{'Root', -1}]
	mut parent := 0
	for index in 0 .. depth {
		source += '/*中😀*/ side${index} int${newline}'
		source += 'inner${index} struct {${newline}'
		expected << Expected{'side${index}', parent}
		expected << Expected{'inner${index}', parent}
		parent = expected.len - 1
	}
	source += 'leaf int${newline}'
	source += ('}' + newline).repeat(depth + 1)
	source += 'fn tail() {}'
	expected << Expected{'leaf', parent}
	expected << Expected{'tail', -1}
	open := '{"textDocument":{"uri":"untitled:symbols","languageId":"v",' +
		'"version":1,"text":${json2.encode(source)}}}'
	assert client.notify('textDocument/didOpen', open)! is Silent
	params := '{"textDocument":{"uri":"untitled:symbols"}}'
	response := client.request('textDocument/documentSymbol', params)!
	payload := response.outcome as Payload
	model := Model{source, encodings[encoding], hierarchical}
	model.verify(payload, expected)!
	cut := rand.intn(source.len + 1)!
	mut boundary := cut
	for boundary > 0 && boundary < source.len {
		if source[boundary] & 0xc0 != 0x80 {
			break
		}
		boundary--
	}
	changed := '{"textDocument":{"uri":"untitled:symbols","version":2},' +
		'"contentChanges":[{"text":${json2.encode(source[..boundary])}}]}'
	assert client.notify('textDocument/didChange', changed)! is Silent
	recovered := client.request('textDocument/documentSymbol', params)!
	truncated := source[..boundary]
	file := File.new(Snapshot.new(truncated)!)!
	mut remaining := []Expected{}
	for symbol in file.symbols() {
		remaining << Expected{symbol.name, symbol.parent}
	}
	recovery := Model{truncated, encodings[encoding], hierarchical}
	recovery.verify(recovered.outcome as Payload, remaining)!
}
