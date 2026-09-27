module main

import modules.analysis { File, Folding }
import modules.rpc { Payload }
import modules.testkit.editor { Client }
import modules.testkit.foldmodel { Model }
import modules.testkit.textmodel { TextModel }
import modules.text { Encoding, Snapshot }
import json2
import rand

fn Campaign.folding_ranges() ! {
	newline := ['\n', '\r', '\r\n'][rand.intn(3)!]
	mut source := 'import os'
	mut expected := []Folding{}
	imports := source.len
	source += newline + 'import math'
	expected << Folding{imports, source.len, .imports}
	source += newline + newline + '// first'
	comment := source.len
	source += newline + '// second'
	expected << Folding{comment, source.len, .comment}
	source += newline + newline + 'fn f(){'
	mut starts := [source.len]
	source += '/*中😀*/'
	for _ in 0 .. rand.intn(12)! {
		source += 'call('
		starts << source.len
		source += newline
	}
	source += 'value' + newline
	for starts.len > 1 {
		expected << Folding{starts.pop(), source.len, .region}
		source += ')' + newline
	}
	expected << Folding{starts[0], source.len, .region}
	source += '}'
	expected.sort(a.start < b.start)
	encoding := rand.intn(3)!
	names := ['utf-8', 'utf-16', 'utf-32']
	encodings := [Encoding.utf8, .utf16, .utf32]
	line_only := rand.intn(2)! == 0
	limit := rand.intn(10)! - 1
	kinds := ['region', 'comment', 'imports'][..rand.intn(4)!]
	options := '{"general":{"positionEncodings":["${names[encoding]}"]},' +
		'"textDocument":{"foldingRange":{"lineFoldingOnly":${line_only},' +
		'"foldingRangeKind":{"valueSet":${json2.encode(kinds)}}'
	raw := if limit < 0 {
		options + '}}}'
	} else {
		options + ',"rangeLimit":${limit}}}}'
	}
	mut client := Client.initialize(raw)!
	model := Model{source, encodings[encoding], line_only, limit, kinds}
	Campaign.check_folding(mut client, model, expected, 1)!
	boundaries := (TextModel{source}).boundaries(.utf8)
	cut := boundaries[rand.intn(boundaries.len)!].offset
	changed := source[..cut]
	file := File.new(Snapshot.new(changed)!)!
	mutated := Model{changed, encodings[encoding], line_only, limit, kinds}
	Campaign.check_folding(mut client, mutated, file.folds()!, 2)!
}

fn Campaign.check_folding(mut client Client, model Model,
	expected []Folding, version int) ! {
	file := File.new(Snapshot.new(model.source)!)!
	folds := file.folds()!
	assert folds == expected
	model.verify(folds)
	if version == 1 {
		open := '{"textDocument":{"uri":"untitled:fold","languageId":"v",' +
			'"version":1,"text":${json2.encode(model.source)}}}'
		client.notify('textDocument/didOpen', open)!
	} else {
		change := '{"textDocument":{"uri":"untitled:fold","version":2},' +
			'"contentChanges":[{"text":${json2.encode(model.source)}}]}'
		client.notify('textDocument/didChange', change)!
	}
	params := '{"textDocument":{"uri":"untitled:fold"}}'
	response := client.request('textDocument/foldingRange', params)!
	model.report(expected, response.outcome as Payload)!
}
