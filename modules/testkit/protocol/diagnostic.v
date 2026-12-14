module protocol

import modules.lsp { Diagnostic, DiagnosticReport }
import modules.testkit.semantic { LocalModel }
import modules.testkit.text as textkit { Coordinates, TextModel }
import modules.text { Encoding }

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
	local := LocalModel.new(m.source)!
	parsed := local.file.syntax
	checked := local.project.diagnostics(local.id, local.file, none)!
	issues := checked.issues
	syntax_count := parsed.lexical.len + parsed.diagnostics.len
	if items.len != syntax_count + issues.len {
		counts := '${syntax_count} syntax and ${issues.len} semantic'
		return error('expected ${counts} diagnostics, got ${items.len}')
	}
	if items.len == 0 { return }
	positions := (TextModel{m.source}).boundaries(m.encoding)
	mut check := DiagnosticItems{items, positions, 0}
	check.compare('lexer', parsed.lexical)!
	check.compare('parser', parsed.diagnostics)!
	check.compare('semantic', issues)!
	for i, issue in issues {
		assert items[syntax_count + i].message == issue.message
	}
}

struct DiagnosticItems {
	items     []Diagnostic
	positions Coordinates
mut:
	index int
}

fn (mut c DiagnosticItems) compare[T](domain string, issues []T) ! {
	for issue in issues {
		item := c.items[c.index]
		c.index++
		assert item.code == '${domain}.${issue.code}'
		assert item.severity == 1 && item.source == 'vpls'
		assert c.positions.offset(item.range.start)! == issue.start
		assert c.positions.offset(item.range.end)! == issue.end
		assert item.message.len > 0
	}
}
