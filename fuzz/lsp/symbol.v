module main

import modules.testkit.semantic { ItemModel }
import modules.hir { Surface }
import modules.server { Silent }
import modules.analysis { Outline }
import modules.rpc { Payload }
import modules.testkit.protocol { Client, ExpectedSymbol, SymbolModel }
import modules.lexer { NameMatch, Pattern, SourceFilter }
import modules.text { Snapshot }
import json2
import os
import rand

fn Campaign.document_symbols() ! {
	encoding := rand.element(position_encodings)!
	hierarchical := rand.intn(2)! == 0
	capabilities := '{"general":{"positionEncodings":' +
		'["${encoding.wire}"]},"textDocument":{"documentSymbol":{' +
		'"hierarchicalDocumentSymbolSupport":${hierarchical}}}}'
	mut client := Client.initialize(capabilities)!
	newline := rand.element(document_line_endings)!
	depth := rand.intn(8)!
	mut source := 'struct Root {${newline}'
	mut expected := [ExpectedSymbol{'Root', -1}]
	mut parent := 0
	for index in 0 .. depth {
		source += '/*中😀*/ side${index} int${newline}'
		source += 'inner${index} struct {${newline}'
		expected << ExpectedSymbol{'side${index}', parent}
		expected << ExpectedSymbol{'inner${index}', parent}
		parent = expected.len - 1
	}
	source += 'leaf int${newline}'
	source += ('}' + newline).repeat(depth + 1)
	source += 'fn tail() {}'
	expected << ExpectedSymbol{'leaf', parent}
	expected << ExpectedSymbol{'tail', -1}
	open := '{"textDocument":{"uri":"untitled:symbols","languageId":"v",' +
		'"version":1,"text":${json2.encode(source)}}}'
	assert client.notify('textDocument/didOpen', open)! is Silent
	params := '{"textDocument":{"uri":"untitled:symbols"}}'
	response := client.request('textDocument/documentSymbol', params)!
	payload := response.outcome as Payload
	model := SymbolModel{source, encoding.units, hierarchical}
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
	snapshot := Snapshot.new(truncated)!
	file := semantic.file(.file, snapshot)!
	declarations := semantic.file(.declarations, snapshot)!
	symbols := Outline.read(file.syntax.tree)!.items
	assert Outline.read(declarations.syntax.tree)!.items == symbols
	mut remaining := []ExpectedSymbol{}
	filter := SourceFilter.new(truncated)!
	for symbol in symbols {
		assert filter.may_contain(NameMatch.substring.fragments(symbol.name))
		start := rand.intn(symbol.name.len + 1)!
		query := Pattern.folded(symbol.name[start..].to_upper_ascii())
		assert filter.may_contain(query.fragments)
		assert query.may_match_source(truncated)!
		remaining << ExpectedSymbol{symbol.name, symbol.parent}
	}
	recovery := SymbolModel{truncated, encoding.units, hierarchical}
	recovery.verify(recovered.outcome as Payload, remaining)!
}

fn (paths Corpus) symbols() ! {
	mut total := 0
	for path in paths {
		total += Campaign.inspect_symbol_file(path)!
	}
	println('files=${paths.len}; symbols=${total}')
}

fn Campaign.inspect_symbol_file(path string) !int {
	snapshot := Snapshot.new(os.read_file(path)!)!
	file := semantic.file(.file, snapshot)!
	symbols := Outline.read(file.syntax.tree)!.items
	outline := semantic.file(.declarations, snapshot)!
	assert Outline.read(outline.syntax.tree)!.items == symbols, path
	declared := Surface.lower(outline.syntax.tree)
	complete := Surface.lower(file.syntax.tree)
	ItemModel.compare(declared, complete)
	assert declared.origins == complete.origins, path
	mut previous := 0
	for index, symbol in symbols {
		assert symbol.name.len > 0
		assert symbol.selection_start >= previous
		assert symbol.start <= symbol.selection_start
		assert symbol.selection_start < symbol.selection_end
		assert symbol.selection_end <= symbol.end
		assert symbol.end <= snapshot.content.len
		assert symbol.parent >= -1 && symbol.parent < index
		snapshot.position(symbol.start, .utf16)!
		snapshot.position(symbol.end, .utf16)!
		snapshot.position(symbol.selection_start, .utf16)!
		snapshot.position(symbol.selection_end, .utf16)!
		previous = symbol.selection_end
		parent := symbol.parent
		assert parent < 0 || symbols[parent].start <= symbol.start
		assert parent < 0 || symbol.end <= symbols[parent].end
	}
	assert Outline.read(file.syntax.tree)!.items == symbols
	println('file\t${path}\t${symbols.len}')
	return symbols.len
}
