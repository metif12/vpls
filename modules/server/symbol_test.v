module server

import modules.testkit.protocol
import modules.rpc { Id, Payload, Request, Response }
import modules.lsp
import modules.vfs { Store }

fn test_symbol_and_diagnostic_queries_share_the_same_parse() {
	mut store := &Store{}
	store.open('untitled:x', 1, 'struct Item { value int }')!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	before := session.analysis('untitled:x')!
	identifier := lsp.DocumentIdentifier{ uri: 'untitled:x' }
	params := lsp.DocumentSymbolParams{ text_document: identifier }
	payload := Payload.from(params)
	for method in ['textDocument/documentSymbol', 'textDocument/diagnostic'] {
		request := Request{Id(i32(1)), method, payload}
		response := session.handle(request) as Response
		assert response.outcome is Payload
		if method == 'textDocument/documentSymbol' {
			result := response.outcome as Payload
			items := result.decode[[]lsp.SymbolInformation]()!
			assert items.map(it.name) == ['Item', 'value']
		}
		after := session.analysis('untitled:x')!
		assert voidptr(after.syntax) == voidptr(before.syntax)
		assert voidptr(after.text) == voidptr(before.text)
	}
}
