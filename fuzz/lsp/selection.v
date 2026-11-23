module main

import modules.testkit.semantic
import modules.rpc { Payload }
import modules.testkit.protocol { Client, SelectionModel }
import modules.testkit.text as textkit { TextModel }
import modules.text { Encoding, Position, Snapshot }
import json2
import os
import rand

fn Campaign.selection_ranges() ! {
	depth := rand.intn(12)!
	newline := rand.element(document_line_endings)!
	source := 'fn f(){/*中😀*/' + 'call('.repeat(depth) +
		'left+right' + ')'.repeat(depth) + '}' + newline + 'fn tail() {}'
	encoding := rand.element(position_encodings)!
	mut client := Client.start(encoding.wire)!
	open := '{"textDocument":{"uri":"untitled:selection","languageId":"v",' +
		'"version":1,"text":${json2.encode(source)}}}'
	client.notify('textDocument/didOpen', open)!
	Campaign.verify_selections(mut client, source, encoding.units)!
	scalars := TextModel{source}
	boundaries := scalars.boundaries(.utf8)
	cut := boundaries[rand.intn(boundaries.len)!].offset
	changed := source[..cut]
	change := '{"textDocument":{"uri":"untitled:selection","version":2},' +
		'"contentChanges":[{"text":${json2.encode(changed)}}]}'
	client.notify('textDocument/didChange', change)!
	Campaign.verify_selections(mut client, changed, encoding.units)!
}

fn Campaign.verify_selections(mut client Client, source string,
	encoding Encoding) ! {
	file := semantic.file(.file, Snapshot.new(source)!)!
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
	model.verify(offsets, selected)
	params := '{"textDocument":{"uri":"untitled:selection"},' +
		'"positions":${json2.encode(positions)}}'
	response := client.request('textDocument/selectionRange', params)!
	model.report(offsets, response.outcome as Payload, encoding)!
}

fn (paths Corpus) selections() ! {
	mut total := 0
	for path in paths {
		file := semantic.file(.file, Snapshot.new(os.read_file(path)!)!)!
		scalars := TextModel{file.text.content}
		boundaries := scalars.boundaries(.utf8)
		mut offsets := [file.text.content.len, 0]
		for part in 1 .. 8 {
			slot := (boundaries.len - 1) * part / 8
			offsets << boundaries[slot].offset
		}
		model := SelectionModel{file.syntax.tree}
		selected := file.selections(offsets)!
		model.verify(offsets, selected)
		for range in selected.ranges {
			file.text.position(range.start, .utf16)!
			file.text.position(range.end, .utf16)!
		}
		total += selected.ranges.len
		println('file\t${path}\t${selected.ranges.len}')
	}
	println('files=${paths.len}; ranges=${total}')
}
