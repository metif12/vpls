module server

import modules.rpc { Codec, Payload, Response }
import modules.vfs { Store }

fn test_selection_query_reuses_the_document_analysis() {
	mut store := Store.new()
	store.open('untitled:x', 1, 'fn f(){g()}')!
	mut session := Session.new(store)
	session.state = .running
	before := session.analysis('untitled:x')!
	raw := '{"textDocument":{"uri":"untitled:x"},' +
		'"positions":[{"line":0,"character":7}]}'
	input := '{"jsonrpc":"2.0","id":1,' +
		'"method":"textDocument/selectionRange","params":${raw}}'
	request := Codec{}.decode(input)!
	response := session.handle(request) as Response
	assert response.outcome is Payload
	after := session.analysis('untitled:x')!
	assert voidptr(after.file) == voidptr(before.file)
	assert after.result_id == before.result_id
}

fn test_selection_deep_response_keeps_the_entire_pipeline_iterative() {
	depth := 3000
	source := 'fn f(){' + '('.repeat(depth) + 'x' + ')'.repeat(depth) + '}'
	mut store := Store.new()
	store.open('untitled:x', 1, source)!
	mut session := Session.new(store)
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
