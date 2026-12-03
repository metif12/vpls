module lsp

import json2

fn test_rename_negotiates_prepare_support() {
	assert !ClientCapabilities{}.negotiate().rename.prepare_provider
	encoded := '{"textDocument":{"rename":{"prepareSupport":true}}}'
	client := json2.decode[ClientCapabilities](encoded)!
	options := client.negotiate().rename
	assert options.prepare_provider
	assert json2.encode(options) == '{"prepareProvider":true}'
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
