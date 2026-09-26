module lsp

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
		assert provider.identifier == syntax_diagnostics
		assert !provider.inter_file_dependencies
		assert !provider.workspace_diagnostics
	}
}

fn test_reports_preserve_empty_items_and_omit_items_when_unchanged() {
	full := FullDiagnosticReport{ result_id: '0:1' }
	unchanged := UnchangedDiagnosticReport{ result_id: '0:1' }
	full_json := json2.decode[map[string]json2.Any](json2.encode(full))!
	unchanged_json := json2.decode[map[string]json2.Any](json2.encode(unchanged))!
	assert full_json['kind']! as string == 'full'
	assert (full_json['items']! as []json2.Any).len == 0
	assert unchanged_json['kind']! as string == 'unchanged'
	assert unchanged_json['resultId']! as string == '0:1'
	assert 'items' !in unchanged_json
}
