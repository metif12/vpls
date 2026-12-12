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
	budget := rand.intn(10)!
	limit := if budget > 0 { ?int(budget - 1) } else { none }
	kinds := ['region', 'comment', 'imports'][..rand.intn(4)!]
	options := '{"general":{"positionEncodings":["${encoding.wire}"]},' +
		'"textDocument":{"foldingRange":{"lineFoldingOnly":${line_only},' +
		'"foldingRangeKind":{"valueSet":${json2.encode(kinds)}}'
	raw := if count := limit {
		options + ',"rangeLimit":${count}}}}'
	} else {
		options + '}}}'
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
	model.verify(folds)!
	uri := 'untitled:fold'
	if version == 1 {
		client.open(uri, version, model.source)!
	} else {
		client.change(uri, version, model.source)!
	}
	params := '{"textDocument":{"uri":"untitled:fold"}}'
	response := client.request('textDocument/foldingRange', params)!
	model.report(expected, response.outcome as Payload)!
}

fn (d DocumentCheck) folds() ![]Folding {
	folds := d.File.folds()!
	model := FoldingModel{ source: d.text.content }
	model.verify(folds)!
	for fold in folds { d.text.range(fold.start, fold.end, .utf16)! }
	return folds
}

fn (paths Corpus) folds() ! {
	mut total := 0
	for path in paths {
		file := semantic.file(.file, Snapshot.new(os.read_file(path)!)!)!
		folds := DocumentCheck{file}.folds()!
		assert file.folds()! == folds
		total += folds.len
		println('file\t${path}\t${folds.len}')
	}
	println('files=${paths.len}; folds=${total}')
}
