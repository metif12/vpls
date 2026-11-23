module server

import modules.testkit.protocol
import modules.rpc { Codec, Payload, Response }
import modules.vfs { Store }

fn test_selection_deep_response_keeps_the_entire_pipeline_iterative() {
	depth := 3000
	source := 'fn f(){' + '('.repeat(depth) + 'x' + ')'.repeat(depth) + '}'
	mut store := &Store{}
	store.open('untitled:x', 1, source)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	params := '{"textDocument":{"uri":"untitled:x"},' +
		'"positions":[{"line":0,"character":${depth + 7}}]}'
	input := '{"jsonrpc":"2.0","id":1,' +
		'"method":"textDocument/selectionRange","params":${params}}'
	response := session.handle(Codec{}.decode(input)!) as Response
	assert response.outcome is Payload
	encoded := response.encode()
	assert encoded.count('"range":') == depth + 3
	assert encoded.count('"parent":') == depth + 2
}
