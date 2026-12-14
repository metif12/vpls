module main

import modules.analysis { File }
import modules.rpc { Payload }
import modules.testkit.protocol { Client, SelectionModel }
import modules.testkit.text as textkit { TextModel }
import modules.text { Encoding, Position, Snapshot }
import json2
import rand

fn Campaign.selection_ranges() ! {
	depth := rand.intn(12)!
	newline := rand.element(document_line_endings)!
	source := 'fn f(){/*中😀*/' + 'call('.repeat(depth) +
		'left+right' + ')'.repeat(depth) + '}' + newline + 'fn tail() {}'
	encoding := rand.element(position_encodings)!
	mut client := Client.start(encoding.wire)!
	client.open('untitled:selection', 1, source)!
	Campaign.verify_selections(mut client, source, encoding.units)!
	scalars := TextModel{source}
	boundaries := scalars.boundaries(.utf8)
	cut := boundaries[rand.intn(boundaries.len)!].offset
	changed := source[..cut]
	client.change('untitled:selection', 2, changed)!
	Campaign.verify_selections(mut client, changed, encoding.units)!
}

fn Campaign.verify_selections(mut client Client, source string,
	encoding Encoding) ! {
	file := File.parse(Snapshot.new(source)!, .file)!
	model := SelectionModel{file.syntax.tree}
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
	model.verify(offsets, selected)!
	params := '{"textDocument":{"uri":"untitled:selection"},' +
		'"positions":${json2.encode(positions)}}'
	response := client.request('textDocument/selectionRange', params)!
	model.report(offsets, response.outcome as Payload, encoding)!
}
