module main

import modules.testkit.semantic
import modules.analysis { Folding }
import modules.rpc { Payload }
import modules.testkit.protocol { Client, FoldingModel }
import modules.testkit.text as textkit { TextModel }
import modules.text { Snapshot }
import json2
import os
import rand

fn Campaign.folding_ranges() ! {
	newline := rand.element(document_line_endings)!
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
	encoding := rand.element(position_encodings)!
	line_only := rand.intn(2)! == 0
	limit := rand.intn(10)! - 1
	kinds := ['region', 'comment', 'imports'][..rand.intn(4)!]
	options := '{"general":{"positionEncodings":["${encoding.wire}"]},' +
		'"textDocument":{"foldingRange":{"lineFoldingOnly":${line_only},' +
		'"foldingRangeKind":{"valueSet":${json2.encode(kinds)}}'
	raw := if limit < 0 {
		options + '}}}'
	} else {
		options + ',"rangeLimit":${limit}}}}'
	}
	mut client := Client.initialize(raw)!
	model := FoldingModel{source, encoding.units, line_only, limit, kinds}
	Campaign.check_folding(mut client, model, expected, 1)!
	boundaries := (TextModel{source}).boundaries(.utf8)
	cut := boundaries[rand.intn(boundaries.len)!].offset
	changed := source[..cut]
	file := semantic.file(.file, Snapshot.new(changed)!)!
	mutated := FoldingModel{changed, encoding.units, line_only, limit, kinds}
	Campaign.check_folding(mut client, mutated, file.folds()!, 2)!
}

fn Campaign.check_folding(mut client Client, model FoldingModel,
	expected []Folding, version int) ! {
	file := semantic.file(.file, Snapshot.new(model.source)!)!
	folds := file.folds()!
	assert folds == expected
	model.verify(folds)
	content := json2.encode(model.source)
	if version == 1 {
		open := '{"textDocument":{"uri":"untitled:fold","languageId":"v",' +
			'"version":1,"text":${content}}}'
		client.notify('textDocument/didOpen', open)!
	} else {
		change := '{"textDocument":{"uri":"untitled:fold","version":2},' +
			'"contentChanges":[{"text":${content}}]}'
		client.notify('textDocument/didChange', change)!
	}
	params := '{"textDocument":{"uri":"untitled:fold"}}'
	response := client.request('textDocument/foldingRange', params)!
	model.report(expected, response.outcome as Payload)!
}

fn (paths Corpus) folds() ! {
	mut total := 0
	for path in paths {
		total += Campaign.inspect_folding_file(path)!
	}
	println('files=${paths.len}; folds=${total}')
}

fn Campaign.inspect_folding_file(path string) !int {
	file := semantic.file(.file, Snapshot.new(os.read_file(path)!)!)!
	folds := file.folds()!
	model := FoldingModel{ source: file.text.content }
	model.verify(folds)
	for fold in folds {
		file.text.position(fold.start, .utf16)!
		file.text.position(fold.end, .utf16)!
	}
	assert file.folds()! == folds
	println('file\t${path}\t${folds.len}')
	return folds.len
}
