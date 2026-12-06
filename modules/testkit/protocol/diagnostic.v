module protocol

import modules.lexer { Lexed }
import modules.lsp { DiagnosticReport }
import modules.parser { EntryPoint }
import modules.testkit.text as textkit { TextModel }
import modules.text { Encoding, Position }

pub const pull_method = 'textDocument/diagnostic'

pub struct DiagnosticModel {
pub:
	source   string
	encoding Encoding
}

pub fn (m DiagnosticModel) verify(report DiagnosticReport) ! {
	assert report.kind == .full
	assert report.result_id.len > 0
	items := report.items or { return error('expected diagnostics') }
	parsed := EntryPoint.file.parse(Lexed.new(m.source))!
	syntax_count := parsed.lexical.len + parsed.diagnostics.len
	assert items.len >= syntax_count
	for issue in items[syntax_count..] {
		assert issue.code.starts_with('semantic.')
		assert issue.range.start < issue.range.end
	}
	mut positions := map[int]Position{}
	for boundary in (TextModel{m.source}).boundaries(m.encoding) {
		positions[boundary.offset] = boundary.position
	}
	for index, diagnostic in parsed.lexical {
		item := items[index]
		assert item.code == 'lexer.${diagnostic.code}'
		assert item.range.start == positions[diagnostic.start]!
		assert item.range.end == positions[diagnostic.end]!
	}
	for index, diagnostic in parsed.diagnostics {
		item := items[parsed.lexical.len + index]
		assert item.code == 'parser.${diagnostic.code}'
		assert item.range.start == positions[diagnostic.start]!
		assert item.range.end == positions[diagnostic.end]!
	}
	for item in items {
		assert item.severity == 1
		assert item.source == 'vpls'
		assert item.message.len > 0
	}
}
