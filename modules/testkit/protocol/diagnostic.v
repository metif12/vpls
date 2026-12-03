module protocol

import modules.lexer { Lexed }
import modules.lsp { FullDiagnosticReport }
import modules.parser { EntryPoint }
import modules.testkit.text as textkit { TextModel }
import modules.text { Encoding, Position }

pub struct DiagnosticModel {
pub:
	source   string
	encoding Encoding
}

pub fn (m DiagnosticModel) verify(report FullDiagnosticReport) ! {
	assert report.kind == 'full'
	assert report.result_id.len > 0
	parsed := EntryPoint.file.parse(Lexed.new(m.source))!
	syntax_count := parsed.lexical.len + parsed.diagnostics.len
	assert report.items.len >= syntax_count
	for issue in report.items[syntax_count..] {
		assert issue.code == 'semantic.type_mismatch'
		assert issue.range.start < issue.range.end
	}
	mut positions := map[int]Position{}
	for boundary in (TextModel{m.source}).boundaries(m.encoding) {
		positions[boundary.offset] = boundary.position
	}
	for index, diagnostic in parsed.lexical {
		item := report.items[index]
		assert item.code == 'lexer.${diagnostic.code}'
		assert item.range.start == positions[diagnostic.start]!
		assert item.range.end == positions[diagnostic.end]!
	}
	for index, diagnostic in parsed.diagnostics {
		item := report.items[parsed.lexical.len + index]
		assert item.code == 'parser.${diagnostic.code}'
		assert item.range.start == positions[diagnostic.start]!
		assert item.range.end == positions[diagnostic.end]!
	}
	for item in report.items {
		assert item.severity == 1
		assert item.source == 'vpls'
		assert item.message.len > 0
	}
}
