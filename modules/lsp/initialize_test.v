module lsp

import json2

fn test_initialize_workspace_roots_prefer_folders_and_preserve_empty() {
	cases := {
		'':                                                   []string{}
		',"rootUri":null,"workspaceFolders":null':            []string{}
		',"rootUri":"file:/a"':                               ['file:/a']
		',"rootUri":"file:/a","workspaceFolders":[]':         []string{}
		',"workspaceFolders":[{"uri":"file:/b","name":"b"}]': ['file:/b']
	}
	for fields, expected in cases {
		packet := '{"capabilities":{}${fields}}'
		params := json2.decode[InitializeParams](packet, strict: true)!
		assert params.roots() == expected
	}
}

fn test_initialize_rejects_malformed_workspace_roots() {
	fields := [
		'"rootUri":42',
		'"workspaceFolders":{}',
		'"workspaceFolders":[{}]',
		'"workspaceFolders":[{"uri":false,"name":"x"}]',
	]
	for field in fields {
		packet := '{"capabilities":{},${field}}'
		if _ := json2.decode[InitializeParams](packet, strict: true) {
			assert false, packet
		}
	}
}

fn test_capability_objects_use_defaults_without_claiming_support() {
	empty := json2.decode[ClientCapabilities]('{}', strict: true)!
	objects := '{"workspace":{"symbol":{}},"textDocument":{' +
		'"completion":{},"definition":{},"typeDefinition":{},' +
		'"hover":{},"signatureHelp":{},"documentSymbol":{},"foldingRange":{}}}'
	explicit := json2.decode[ClientCapabilities](objects, strict: true)!
	assert empty == explicit
	assert empty.negotiate().diagnostic_provider == none
	assert !empty.negotiate().rename.prepare_provider
	assert empty.tokens()!.provider == none
	advertised := '{"textDocument":{"diagnostic":{}}}'
	diagnostics := json2.decode[ClientCapabilities](advertised, strict: true)!
	assert diagnostics.negotiate().diagnostic_provider != none
}

fn test_nonnullable_capability_objects_reject_null_and_scalars() {
	fields := ['workspace', 'textDocument']
	for field in fields {
		packet := '{"${field}":null}'
		if _ := json2.decode[ClientCapabilities](packet, strict: true) {
			assert false, packet
		}
	}
	packets := [
		'{"textDocument":{"completion":null}}',
		'{"textDocument":{"definition":false}}',
		'{"workspace":{"symbol":[]}}',
	]
	for packet in packets {
		if _ := json2.decode[ClientCapabilities](packet, strict: true) {
			assert false, packet
		}
	}
}

fn test_will_rename_registration_uses_local_files_and_folders() {
	enabled := '{"workspace":{"fileOperations":{"willRename":true}}}'
	client := json2.decode[ClientCapabilities](enabled, strict: true)!
	registration := client.negotiate().workspace?.file_operations?
	filters := registration.will_rename.filters
	assert filters.map(it.scheme) == ['file', 'file']
	assert filters.map(it.pattern.glob) == ['**/*.v', '**']
	assert filters.map(it.pattern.matches) == ['file', 'folder']
	empty := ClientCapabilities{}.negotiate()
	assert empty.workspace?.file_operations == none
}
