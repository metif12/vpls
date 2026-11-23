module lsp

import json2

fn test_rename_provider_requires_versioned_document_changes() {
	assert ClientCapabilities{}.negotiate().rename == none
	encoded := '{"workspace":{"workspaceEdit":{"documentChanges":true}}}'
	client := json2.decode[ClientCapabilities](encoded)!
	options := client.negotiate().rename?
	assert !options.prepare_provider
	assert json2.encode(options) == '{"prepareProvider":false}'
	params := '{"textDocument":{"uri":"untitled:rename"},' +
		'"position":{"line":0,"character":1},"newName":"value"}'
	decoded := json2.decode[RenameParams](params, strict: true)!
	assert decoded.new_name == 'value'
	assert decoded.position.position()!.character == 1
	invalid := params.replace('"newName":"value"', '"newName":null')
	if _ := json2.decode[RenameParams](invalid, strict: true) {
		assert false
	}
}

fn test_rename_negotiation_preserves_diagnostics_across_workspace_defaults() {
	cases := {
		'null':                                        false
		'{}':                                          false
		'{"workspaceEdit":null}':                      false
		'{"workspaceEdit":{}}':                        false
		'{"workspaceEdit":{"documentChanges":false}}': false
		'{"workspaceEdit":{"documentChanges":true}}':  true
	}
	for workspace, supported in cases {
		params := '{"workspace":${workspace},' +
			'"textDocument":{"diagnostic":{}}}'
		client := json2.decode[ClientCapabilities](params)!
		options := client.negotiate()
		assert (options.rename != none) == supported
		assert options.diagnostic_provider != none
	}
}
