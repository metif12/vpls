module main

import modules.lsp { SymbolInformation }
import modules.rpc { Payload, RemoteError }
import modules.testkit.protocol { Client }

fn test_workspace_symbols_follow_sync_recovery_close_and_reopen() {
	mut client := Client.start('utf-16')!
	open := '{"textDocument":{"uri":"untitled:workspace","languageId":"v",' +
		'"version":1,"text":"struct Before {}"}}'
	client.notify('textDocument/didOpen', open)!
	query := '{"query":""}'
	before := client.request('workspace/symbol', query)!
	original := (before.outcome as Payload).decode[[]SymbolInformation]()!
	assert original[0].name == 'Before'
	broken := '{"textDocument":{"uri":"untitled:workspace","version":2},' +
		'"contentChanges":[{}]}'
	client.notify('textDocument/didChange', broken)!
	lost := client.request('workspace/symbol', query)!
	assert (lost.outcome as RemoteError).code == -32801
	fixed := '{"textDocument":{"uri":"untitled:workspace","version":3},' +
		'"contentChanges":[{"text":"struct After {}"}]}'
	client.notify('textDocument/didChange', fixed)!
	updated := client.request('workspace/symbol', query)!
	warm := updated.outcome as Payload
	assert warm.decode[[]SymbolInformation]()![0].name == 'After'
	mut fresh := Client.start('utf-16')!
	fresh.store.open('untitled:workspace', 3, 'struct After {}')!
	cold := fresh.request('workspace/symbol', query)!
	assert (cold.outcome as Payload).to_json() == warm.to_json()
	closed := '{"textDocument":{"uri":"untitled:workspace"}}'
	client.notify('textDocument/didClose', closed)!
	empty := client.request('workspace/symbol', query)!
	assert (empty.outcome as Payload).to_json() == '[]'
	client.notify('textDocument/didOpen', open)!
	reopened := client.request('workspace/symbol', query)!
	assert reopened.encode() == before.encode()
}

fn test_workspace_symbols_empty_kind_set_and_missing_workspace_capability() {
	capabilities := '{"workspace":{"symbol":{"symbolKind":{"valueSet":[]}}}}'
	mut client := Client.initialize(capabilities)!
	client.store.open('untitled:empty-kinds', 1, 'struct Item {}')!
	response := client.request('workspace/symbol', '{"query":""}')!
	assert (response.outcome as Payload).to_json() == '[]'
}
