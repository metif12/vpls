module main

import modules.testkit.semantic { ItemModel }
import modules.hir { Surface }
import modules.server { Silent }
import modules.analysis { File, Outline, Symbol }
import modules.rpc { Payload }
import modules.testkit.protocol { Client, ExpectedSymbol, SymbolModel }
import modules.text { Snapshot }
import modules.parser { Parse }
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
	assert client.open('untitled:symbols', 1, source)! is Silent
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
	truncated := source[..boundary]
	assert client.change('untitled:symbols', 2, truncated)! is Silent
	recovered := client.request('textDocument/documentSymbol', params)!
	snapshot := Snapshot.new(truncated)!
	file := semantic.file(.file, snapshot)!
	declarations := semantic.file(.declarations, snapshot)!
	symbols := Outline.read(file.syntax.tree)!.items
	assert Outline.read(declarations.syntax.tree)!.items == symbols
	remaining := symbols.map(ExpectedSymbol{it.name, it.parent})
	recovery := SymbolModel{truncated, encoding.units, hierarchical}
	recovery.verify(recovered.outcome as Payload, remaining)!
}

struct DocumentCheck {
	File
}

fn (r Revision) inspect(other &Parse) ! {
	ItemModel.compare(Surface.lower(other.tree), r.surface)!
	full := r.parse.entry == .file
	parsed := if full { r.parse } else { other }
	declared := if full { other } else { r.parse }
	symbols := Outline.read(parsed.tree)!.items
	if Outline.read(declared.tree)!.items != symbols {
		return error('outline symbols')
	}
	snapshot := Snapshot.new(parsed.tree.source) or { return }
	doc := DocumentCheck{File.from(snapshot, parsed)!}
	doc.validate_symbols(symbols)!
	doc.folds()!
	doc.selections()!
}

fn (d DocumentCheck) validate_symbols(rows []Symbol) ! {
	mut previous := 0
	for slot, row in rows {
		d.validate(row, rows[..slot])!
		if row.selection.start < previous { return error('symbol order') }
		previous = row.selection.end
	}
}

fn (d DocumentCheck) validate(row Symbol, prior []Symbol) ! {
	span := row.selection
	if row.name == '' { return error('empty name') }
	if span.start >= span.end { return error('empty symbol selection') }
	if span.start < row.start || span.end > row.end {
		return error('symbol outside declaration')
	}
	d.text.range(row.start, row.end, .utf16)!
	d.text.range(span.start, span.end, .utf16)!
	if row.parent == -1 { return }
	parent := prior[row.parent] or { return error('symbol parent') }
	if parent.start > row.start || row.end > parent.end {
		return error('symbol outside parent')
	}
}

fn (paths Corpus) symbols() ! {
	mut total := 0
	for path in paths {
		snapshot := Snapshot.new(os.read_file(path)!)!
		file := semantic.file(.file, snapshot)!
		symbols := Outline.read(file.syntax.tree)!.items
		DocumentCheck{file}.validate_symbols(symbols)!
		outline := semantic.file(.declarations, snapshot)!
		assert Outline.read(outline.syntax.tree)!.items == symbols, path
		declared := Surface.lower(outline.syntax.tree)
		complete := Surface.lower(file.syntax.tree)
		ItemModel.compare(declared, complete)!
		assert Outline.read(file.syntax.tree)!.items == symbols
		total += symbols.len
		println('file\t${path}\t${symbols.len}')
	}
	println('files=${paths.len}; symbols=${total}')
}
