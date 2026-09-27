module main

import modules.analysis { File }
import modules.rpc { Payload }
import modules.testkit.editor { Client }
import modules.testkit.selectionmodel { Model }
import modules.testkit.textmodel { TextModel }
import modules.text { Encoding, Position, Snapshot }
import json2
import rand

fn Campaign.selection_ranges() ! {
	depth := rand.intn(12)!
	newline := ['\n', '\r', '\r\n'][rand.intn(3)!]
	source := 'fn f(){/*中😀*/' + 'call('.repeat(depth) +
		'left+right' + ')'.repeat(depth) + '}' + newline + 'fn tail() {}'
	encoding := rand.intn(3)!
	names := ['utf-8', 'utf-16', 'utf-32']
	encodings := [Encoding.utf8, .utf16, .utf32]
	mut client := Client.start(names[encoding])!
	open := '{"textDocument":{"uri":"untitled:selection","languageId":"v",' +
		'"version":1,"text":${json2.encode(source)}}}'
	client.notify('textDocument/didOpen', open)!
	Campaign.verify_selections(mut client, source, encodings[encoding])!
	scalars := TextModel{source}
	boundaries := scalars.boundaries(.utf8)
	cut := boundaries[rand.intn(boundaries.len)!].offset
	changed := source[..cut]
	change := '{"textDocument":{"uri":"untitled:selection","version":2},' +
		'"contentChanges":[{"text":${json2.encode(changed)}}]}'
	client.notify('textDocument/didChange', change)!
	Campaign.verify_selections(mut client, changed, encodings[encoding])!
}

fn Campaign.verify_selections(mut client Client, source string,
	encoding Encoding) ! {
	file := File.new(Snapshot.new(source)!)!
	model := Model{file.syntax.tree}
	scalars := TextModel{source}
	boundaries := scalars.boundaries(encoding)
	mut offsets := []int{}
	mut positions := []Position{}
	for _ in 0 .. rand.intn(9)! {
		point := boundaries[rand.intn(boundaries.len)!]
		offsets << point.offset
		positions << point.position
	}
	selected := file.selections(offsets)!
	model.verify(offsets, selected)
	params := '{"textDocument":{"uri":"untitled:selection"},' +
		'"positions":${json2.encode(positions)}}'
	response := client.request('textDocument/selectionRange', params)!
	model.report(offsets, response.outcome as Payload, encoding)!
}
