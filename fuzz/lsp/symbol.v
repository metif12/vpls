module main

import modules.server { Silent }
import modules.analysis { File, Outline, Symbol, Folding }
import modules.rpc { Payload }
import modules.testkit.protocol {
	Client,
	ExpectedSymbol,
	SymbolModel,
	FoldingModel,
	SelectionModel,
}
import modules.text { Snapshot }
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
	for boundary < source.len {
		if boundary == 0 || source[boundary] & 0xc0 != 0x80 { break }
		boundary--
	}
	truncated := source[..boundary]
	assert client.change('untitled:symbols', 2, truncated)! is Silent
	recovered := client.request('textDocument/documentSymbol', params)!
	snapshot := Snapshot.new(truncated)!
	file := File.parse(snapshot, .file)!
	declarations := File.parse(snapshot, .declarations)!
	symbols := Outline.read(file.syntax.tree)!.items
	assert Outline.read(declarations.syntax.tree)!.items == symbols
	remaining := symbols.map(ExpectedSymbol{it.name, it.parent})
	recovery := SymbolModel{truncated, encoding.units, hierarchical}
	recovery.verify(recovered.outcome as Payload, remaining)!
}

struct DocumentCheck {
	File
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

fn (d DocumentCheck) folds() ![]Folding {
	folds := d.File.folds()!
	model := FoldingModel{ source: d.text.content }
	model.verify(folds)!
	for fold in folds { d.text.range(fold.start, fold.end, .utf16)! }
	return folds
}

fn (d DocumentCheck) selections() !int {
	source := d.text.content
	mut offsets := [source.len, 0]
	for part in 1 .. 8 {
		mut at := source.len * part / 8
		for at > 0 && source[at] & 0xc0 == 0x80 { at-- }
		offsets << at
	}
	model := SelectionModel{d.syntax.tree}
	selected := d.File.selections(offsets)!
	model.verify(offsets, selected)!
	for span in selected.ranges {
		d.text.range(span.start, span.end, .utf16)!
	}
	return selected.ranges.len
}
