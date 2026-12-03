module lsp

import modules.testkit.semantic
import modules.text { Position, Range, Snapshot }
import json2

fn test_pull_diagnostics_are_advertised_only_to_supporting_clients() {
	for capabilities, supported in {
		'{}':                                 false
		'{"textDocument":{}}':                false
		'{"textDocument":{"diagnostic":{}}}': true
	} {
		client := json2.decode[ClientCapabilities](capabilities, strict: true)!
		server := client.negotiate()
		encoded := json2.decode[map[string]json2.Any](json2.encode(server))!
		assert ('diagnosticProvider' in encoded) == supported
		if !supported {
			continue
		}
		provider := server.diagnostic_provider?
		assert provider.identifier == diagnostic_identifier
		assert provider.inter_file_dependencies
		assert !provider.workspace_diagnostics
	}
}

fn test_reports_preserve_empty_items_and_omit_items_when_unchanged() {
	full := FullDiagnosticReport{ result_id: '0:1' }
	unchanged := UnchangedDiagnosticReport{ result_id: '0:1' }
	full_json := json2.decode[map[string]json2.Any](json2.encode(full))!
	encoded := json2.encode(unchanged)
	unchanged_json := json2.decode[map[string]json2.Any](encoded)!
	assert full_json['kind']! as string == 'full'
	assert (full_json['items']! as []json2.Any).len == 0
	assert unchanged_json['kind']! as string == 'unchanged'
	assert unchanged_json['resultId']! as string == '0:1'
	assert 'items' !in unchanged_json
}

fn test_missing_delimiter_is_a_zero_width_diagnostic_at_eof() {
	source := 'fn main() {'
	file := semantic.file(.file, Snapshot.new(source)!)!
	report := FullDiagnosticReport.from(file, .utf16, 'test', [])!
	point := Position{0, source.len}
	expected := Diagnostic{
		range:   Range{point, point}
		code:    'parser.expected_token'
		message: "expected '}'"
	}
	assert report.items == [expected]
}

fn test_lexical_diagnostics_keep_codes_messages_and_byte_ranges() {
	sources := {
		'§':     'unexpected_character'
		'/*':    'unterminated_comment'
		"'x":    'unterminated_string'
		'`x':    'unterminated_character'
		"'\${x": 'unterminated_interpolation'
	}
	messages := {
		'unexpected_character':       'unexpected character'
		'unterminated_comment':       'unterminated block comment'
		'unterminated_string':        'unterminated string literal'
		'unterminated_character':     'unterminated character literal'
		'unterminated_interpolation': 'unterminated string interpolation'
	}
	for source, expected in sources {
		file := semantic.file(.file, Snapshot.new(source)!)!
		report := FullDiagnosticReport.from(file, .utf16, 'test', [])!
		diagnostics := report.items
		matches := diagnostics.filter(it.code == 'lexer.${expected}')
		assert matches.len == 1, source
		assert matches[0].message == messages[expected]
		assert matches[0].range.start.line == 0
		assert matches[0].range.end == file.text.position(source.len, .utf16)!
	}
}
