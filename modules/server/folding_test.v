module server

import modules.testkit.protocol
import modules.rpc { Codec, Payload, RemoteError, Response }
import modules.lsp { FoldingRange }
import modules.vfs { Store }

fn test_folding_query_shares_cached_analysis_and_handles_deep_regions() {
	depth := 3000
	source := 'fn f(){\n' + '(\n'.repeat(depth) + 'x' +
		'\n)'.repeat(depth) + '\n}'
	mut store := &Store{}
	store.open('untitled:x', 1, source)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	before := session.analysis('untitled:x')!
	input := '{"jsonrpc":"2.0","id":1,"method":"textDocument/foldingRange",' +
		'"params":{"textDocument":{"uri":"untitled:x"}}}'
	response := session.handle(Codec{}.decode(input)!) as Response
	payload := response.outcome as Payload
	assert payload.decode[[]FoldingRange]()!.len == depth + 1
	assert response.encode().contains('"result":[')
	after := session.analysis('untitled:x')!
	assert voidptr(before.syntax) == voidptr(after.syntax)
}

fn test_invalid_folding_capabilities_leave_initialization_retryable() {
	store := &Store{}
	mut session := Session.new(store, protocol.Workspace{ store: store })
	invalid := '{"jsonrpc":"2.0","id":1,"method":"initialize",' +
		'"params":{"capabilities":{"textDocument":{"foldingRange":' +
		'{"rangeLimit":-1}}}}}'
	response := session.handle(Codec{}.decode(invalid)!) as Response
	failure := response.outcome as RemoteError
	assert failure.code == -32602
	assert failure.message == 'folding rangeLimit must be nonnegative'
	assert session.state == .uninitialized
	valid := '{"jsonrpc":"2.0","id":2,"method":"initialize",' +
		'"params":{"capabilities":{}}}'
	retry := session.handle(Codec{}.decode(valid)!) as Response
	assert retry.outcome is Payload
	assert session.state == .initializing
}
