module server

import modules.lsp { SymbolInformation }
import modules.testkit.protocol { Client }

fn test_symbol_and_diagnostic_queries_share_the_same_parse() {
	mut client := Client.start('utf-16')!
	uri := 'untitled:x'
	client.open(uri, 1, 'struct Item { value int }')!
	before := client.session.analysis(uri)!
	params := '{"textDocument":{"uri":"${uri}"}}'
	method := 'textDocument/documentSymbol'
	items := client.result[[]SymbolInformation](method, params)!
	assert items.map(it.name) == ['Item', 'value']
	listed := client.session.analysis(uri)!
	assert voidptr(listed.syntax) == voidptr(before.syntax)
	assert voidptr(listed.text) == voidptr(before.text)
	client.pull(uri, none)!
	after := client.session.analysis(uri)!
	assert voidptr(after.syntax) == voidptr(before.syntax)
	assert voidptr(after.text) == voidptr(before.text)
}

fn test_symbol_reports_follow_layout_across_revisions() {
	mut client := Client.start('utf-16')!
	uri := 'untitled:layout'
	method := 'textDocument/documentSymbol'
	params := '{"textDocument":{"uri":"${uri}"}}'
	content := '/*中*/ fn first() {}'
	client.open(uri, 1, content)!
	first := client.result[[]SymbolInformation](method, params)!
	anchor := client.session.documents.structure.symbols.anchor?
	client.change(uri, 2, content + '\n// tail')!
	assert client.result[[]SymbolInformation](method, params)! == first
	assert client.session.documents.structure.symbols.anchor? == anchor
	client.change(uri, 3, content.replace('中', 'abc'))!
	updated := client.result[[]SymbolInformation](method, params)!
	assert updated.len == 1
	before := first[0].location.range
	after := updated[0].location.range
	assert after.start.character == before.start.character + 2
	assert after.end.character == before.end.character + 2
}
