module main

import json2
import os
import strconv
import time
import modules.text { Position, Range }
import modules.lsp { LabelOffsets, SignatureHelp, WorkspaceEdit }

struct Client {
mut:
	process &os.Process
	pending string
}

fn Client.start() Client {
	mut process := os.new_process(@VMODROOT + '/build/vpls')
	process.set_redirect_stdio()
	process.run()
	return Client{ process: process }
}

fn (mut c Client) send(body string) {
	header := 'Content-Length: ${body.len}\r\n\r\n'
	c.process.stdin_write(header[..7])
	c.process.stdin_write(header[7..] + body)
}

fn (mut c Client) response() !map[string]json2.Any {
	watch := time.new_stopwatch()
	for !c.pending.contains('\r\n\r\n') {
		c.read(watch)!
	}
	header := c.pending.all_before('\r\n\r\n')
	length := strconv.atoi(header.all_after(':').trim_space())!
	start := header.len + 4
	end := start + length
	for c.pending.len < end {
		c.read(watch)!
	}
	body := c.pending[start..end]
	c.pending = c.pending[end..]
	return json2.decode[map[string]json2.Any](body)!
}

fn (mut c Client) read(watch time.StopWatch) ! {
	for ; watch.elapsed() < 3 * time.second; time.sleep(time.millisecond) {
		chunk := c.process.pipe_read(.stdout) or { continue }
		c.pending += chunk
		return
	}
	return error('server did not respond while stdin remained open')
}

fn (mut c Client) wait() !int {
	watch := time.new_stopwatch()
	for c.process.is_alive() && watch.elapsed() < 3 * time.second {
		time.sleep(time.millisecond)
	}
	if c.process.is_alive() {
		return error('server did not exit')
	}
	c.process.wait()
	return c.process.code
}

fn (mut c Client) close() {
	if c.process.is_alive() {
		c.process.signal_kill()
	}
	c.process.wait()
	c.process.close()
}

fn test_stdio_interactive_lifecycle() {
	mut client := Client.start()
	defer { client.close() }
	client.send('{"jsonrpc":"2.0","id":0,"method":"before"}')
	early := client.response()!
	error := early['error']! as map[string]json2.Any
	assert error['code']!.int() == -32002
	init := '{"jsonrpc":"2.0","id":"你好","method":"initialize",' +
		'"params":{"capabilities":{}}}'
	client.send(init)
	initialized := client.response()!
	assert initialized['id']! as string == '你好'
	result := initialized['result']! as map[string]json2.Any
	capabilities := result['capabilities']! as map[string]json2.Any
	assert capabilities['positionEncoding']! as string == 'utf-16'
	assert capabilities['selectionRangeProvider']!.bool()
	assert capabilities['foldingRangeProvider']!.bool()
	sync := capabilities['textDocumentSync']! as map[string]json2.Any
	assert sync['openClose']!.bool()
	assert sync['change']!.int() == 2
	client.send('{"jsonrpc":"2.0","method":"initialized","params":{}}')
	client.send('{"jsonrpc":"2.0","method":"unknown"}')
	client.send('{"jsonrpc":"2.0","id":"","method":"shutdown"}')
	shutdown := client.response()!
	assert shutdown['id']! as string == ''
	assert shutdown['result']! is json2.Null
	client.send('{"jsonrpc":"2.0","method":"exit"}')
	assert client.wait()! == 0
	assert client.process.stderr_slurp() == ''
	assert client.pending == ''
}

fn test_stdio_signature_help_edits_close_and_reopen() {
	mut client := Client.start()
	defer { client.close() }
	initialize := '{"jsonrpc":"2.0","id":0,"method":"initialize",' +
		'"params":{"capabilities":{"textDocument":{"signatureHelp":{' +
		'"signatureInformation":{"parameterInformation":{' +
		'"labelOffsetSupport":true}}}}}}}'
	client.send(initialize)
	client.response()!
	client.send('{"jsonrpc":"2.0","method":"initialized","params":{}}')
	content := 'fn target(a int, b int) {}\nfn f() { target(1, 2) }'
	opened := '{"jsonrpc":"2.0","method":"textDocument/didOpen",' +
		'"params":{"textDocument":{"uri":"untitled:signature",' +
		'"languageId":"v","version":1,"text":${json2.encode(content)}}}}'
	client.send(opened)
	query := '{"jsonrpc":"2.0","id":1,"method":' +
		'"textDocument/signatureHelp","params":{"textDocument":' +
		'{"uri":"untitled:signature"},"position":{"line":1,"character":19}}}'
	client.send(query)
	first := client.response()!
	initial_json := first['result']!.json_str()
	initial := json2.decode[SignatureHelp[LabelOffsets]](initial_json)!
	assert initial.signatures[0].label == 'fn target(a int, b int)'
	assert initial.active_parameter? == 1
	changed := content.replace('a int, b int', 'rest ...int')
	change := '{"jsonrpc":"2.0","method":"textDocument/didChange",' +
		'"params":{"textDocument":{"uri":"untitled:signature","version":2},' +
		'"contentChanges":[{"text":${json2.encode(changed)}}]}}'
	client.send(change)
	client.send(query)
	second := client.response()!
	updated_json := second['result']!.json_str()
	updated := json2.decode[SignatureHelp[LabelOffsets]](updated_json)!
	assert updated.signatures[0].label == 'fn target(rest ...int)'
	assert updated.active_parameter? == 0
	closed := '{"jsonrpc":"2.0","method":"textDocument/didClose",' +
		'"params":{"textDocument":{"uri":"untitled:signature"}}}'
	client.send(closed)
	client.send(query)
	missing := client.response()!
	fault := missing['error']! as map[string]json2.Any
	assert fault['code']!.int() == -32602
	client.send(opened)
	client.send(query)
	reopened := client.response()!
	restored_json := reopened['result']!.json_str()
	restored := json2.decode[SignatureHelp[LabelOffsets]](restored_json)!
	assert restored == initial
	client.send('{"jsonrpc":"2.0","id":2,"method":"shutdown"}')
	client.response()!
	client.send('{"jsonrpc":"2.0","method":"exit"}')
	assert client.wait()! == 0
	assert client.process.stderr_slurp() == ''
}

fn test_stdio_document_sync_errors_are_notifications() {
	mut client := Client.start()
	defer { client.close() }
	init := '{"jsonrpc":"2.0","id":1,"method":"initialize",' +
		'"params":{"capabilities":{}}}'
	client.send(init)
	client.response()!
	client.send('{"jsonrpc":"2.0","method":"initialized","params":{}}')
	open := '{"jsonrpc":"2.0","method":"textDocument/didOpen",' +
		'"params":{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":"😀"}}}'
	client.send(open)
	client.send('{"jsonrpc":"2.0","id":2,"method":"barrier"}')
	barrier := client.response()!
	assert barrier['id']!.int() == 2
	invalid := '{"jsonrpc":"2.0","method":"textDocument/didChange",' +
		'"params":{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[{}]}}'
	client.send(invalid)
	notification := client.response()!
	assert notification['method']! as string == 'window/logMessage'
	assert 'id' !in notification
	params := notification['params']! as map[string]json2.Any
	assert params['type']!.int() == 1
	client.send('{"jsonrpc":"2.0","id":3,"method":"shutdown"}')
	client.response()!
	client.send('{"jsonrpc":"2.0","method":"exit"}')
	assert client.wait()! == 0
}

fn test_exit_without_shutdown_is_unsuccessful() {
	mut client := Client.start()
	defer { client.close() }
	client.send('{"jsonrpc":"2.0","method":"exit"}')
	assert client.wait()! == 1
	assert client.process.stdout_slurp() == ''
}

fn test_stdio_hierarchical_symbols_and_edits() {
	mut client := Client.start()
	defer { client.close() }
	init := '{"jsonrpc":"2.0","id":1,"method":"initialize",' +
		'"params":{"capabilities":{"textDocument":{"documentSymbol":' +
		'{"hierarchicalDocumentSymbolSupport":true}}}}}'
	client.send(init)
	initialized := client.response()!
	result := initialized['result']! as map[string]json2.Any
	capabilities := result['capabilities']! as map[string]json2.Any
	assert capabilities['documentSymbolProvider']!.bool()
	client.send('{"jsonrpc":"2.0","method":"initialized","params":{}}')
	open := '{"jsonrpc":"2.0","method":"textDocument/didOpen",' +
		'"params":{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":"struct Item { field int }"}}}'
	client.send(open)
	pull := '{"jsonrpc":"2.0","id":2,"method":"textDocument/documentSymbol",' +
		'"params":{"textDocument":{"uri":"untitled:x"}}}'
	client.send(pull)
	first := client.response()!
	roots := first['result']! as []json2.Any
	root := roots[0] as map[string]json2.Any
	assert root['name']! as string == 'Item'
	children := root['children']! as []json2.Any
	child := children[0] as map[string]json2.Any
	assert child['name']! as string == 'field'
	assert 'selectionRange' in child
	change := '{"jsonrpc":"2.0","method":"textDocument/didChange",' +
		'"params":{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[{"text":"fn fresh() {}"}]}}'
	client.send(change)
	client.send(pull)
	second := client.response()!
	items := second['result']! as []json2.Any
	updated := items[0] as map[string]json2.Any
	assert updated['name']! as string == 'fresh'
	client.send('{"jsonrpc":"2.0","id":3,"method":"shutdown"}')
	client.response()!
	client.send('{"jsonrpc":"2.0","method":"exit"}')
	assert client.wait()! == 0
}

fn test_stdio_diagnostics_full_and_unchanged() {
	mut client := Client.start()
	defer { client.close() }
	init := '{"jsonrpc":"2.0","id":1,"method":"initialize",' +
		'"params":{"capabilities":{"textDocument":{"diagnostic":{}}}}}'
	client.send(init)
	initialized := client.response()!
	result := initialized['result']! as map[string]json2.Any
	capabilities := result['capabilities']! as map[string]json2.Any
	provider := capabilities['diagnosticProvider']! as map[string]json2.Any
	assert provider['identifier']! as string == 'vpls.syntax'
	assert !provider['interFileDependencies']!.bool()
	assert !provider['workspaceDiagnostics']!.bool()
	client.send('{"jsonrpc":"2.0","method":"initialized","params":{}}')
	open := '{"jsonrpc":"2.0","method":"textDocument/didOpen",' +
		'"params":{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":"fn f() {"}}}'
	client.send(open)
	pull := '{"jsonrpc":"2.0","id":2,"method":"textDocument/diagnostic",' +
		'"params":{"textDocument":{"uri":"untitled:x"}}}'
	client.send(pull)
	first := client.response()!
	full := first['result']! as map[string]json2.Any
	assert full['kind']! as string == 'full'
	assert (full['items']! as []json2.Any).len == 1
	id := json2.encode(full['resultId']! as string)
	repeat := '{"jsonrpc":"2.0","id":3,"method":"textDocument/diagnostic",' +
		'"params":{"textDocument":{"uri":"untitled:x"},' +
		'"previousResultId":${id}}}'
	client.send(repeat)
	second := client.response()!
	unchanged := second['result']! as map[string]json2.Any
	assert unchanged['kind']! as string == 'unchanged'
	assert 'items' !in unchanged
	client.send('{"jsonrpc":"2.0","id":4,"method":"shutdown"}')
	client.response()!
	client.send('{"jsonrpc":"2.0","method":"exit"}')
	assert client.wait()! == 0
	assert client.process.stderr_slurp() == ''
}

fn test_stdio_selection_ranges_follow_incremental_edits() {
	mut client := Client.start()
	defer { client.close() }
	init := '{"jsonrpc":"2.0","id":1,"method":"initialize",' +
		'"params":{"capabilities":{}}}'
	client.send(init)
	client.response()!
	client.send('{"jsonrpc":"2.0","method":"initialized","params":{}}')
	open := '{"jsonrpc":"2.0","method":"textDocument/didOpen",' +
		'"params":{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":"fn f(){foo}"}}}'
	client.send(open)
	request := '{"jsonrpc":"2.0","id":2,' +
		'"method":"textDocument/selectionRange",' +
		'"params":{"textDocument":{"uri":"untitled:x"},' +
		'"positions":[{"line":0,"character":8}]}}'
	client.send(request)
	first := client.response()!
	items := first['result']! as []json2.Any
	item := items[0] as map[string]json2.Any
	range := json2.decode[Range](json2.encode(item['range']!))!
	assert range == Range{Position{0, 7}, Position{0, 10}}
	change := '{"jsonrpc":"2.0","method":"textDocument/didChange",' +
		'"params":{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[{"range":{"start":{"line":0,"character":7},' +
		'"end":{"line":0,"character":10}},"text":"bar_baz"}]}}'
	client.send(change)
	client.send(request)
	second := client.response()!
	updated := second['result']! as []json2.Any
	fresh := updated[0] as map[string]json2.Any
	selected := json2.decode[Range](json2.encode(fresh['range']!))!
	assert selected == Range{Position{0, 7}, Position{0, 14}}
	client.send('{"jsonrpc":"2.0","id":3,"method":"shutdown"}')
	client.response()!
	client.send('{"jsonrpc":"2.0","method":"exit"}')
	assert client.wait()! == 0
	assert client.process.stderr_slurp() == ''
}

fn test_stdio_folding_ranges_follow_incremental_edits() {
	mut client := Client.start()
	defer { client.close() }
	init := '{"jsonrpc":"2.0","id":1,"method":"initialize",' +
		'"params":{"capabilities":{"textDocument":{"foldingRange":' +
		'{"lineFoldingOnly":true}}}}}'
	client.send(init)
	client.response()!
	client.send('{"jsonrpc":"2.0","method":"initialized","params":{}}')
	open := '{"jsonrpc":"2.0","method":"textDocument/didOpen",' +
		'"params":{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":"fn f(){\\nwork()\\n}\\n"}}}'
	client.send(open)
	request := '{"jsonrpc":"2.0","id":2,"method":"textDocument/foldingRange",' +
		'"params":{"textDocument":{"uri":"untitled:x"}}}'
	client.send(request)
	first := client.response()!
	items := first['result']! as []json2.Any
	item := items[0] as map[string]json2.Any
	assert item['startLine']!.int() == 0
	assert item['endLine']!.int() == 1
	assert 'startCharacter' !in item
	change := '{"jsonrpc":"2.0","method":"textDocument/didChange",' +
		'"params":{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[{"range":{"start":{"line":1,"character":0},' +
		'"end":{"line":2,"character":0}},"text":""}]}}'
	client.send(change)
	client.send(request)
	second := client.response()!
	assert (second['result']! as []json2.Any).len == 0
	client.send('{"jsonrpc":"2.0","id":3,"method":"shutdown"}')
	client.response()!
	client.send('{"jsonrpc":"2.0","method":"exit"}')
	assert client.wait()! == 0
}

fn test_stdio_navigation_links_follow_edits_and_close() {
	for method in ['definition', 'typeDefinition'] {
		mut client := Client.start()
		defer { client.close() }
		client.navigation_transcript(method)!
	}
}

fn (mut client Client) navigation_transcript(method string) ! {
	init := '{"jsonrpc":"2.0","id":1,"method":"initialize",' +
		'"params":{"capabilities":{"textDocument":' +
		'{"${method}":{"linkSupport":true}}}}}'
	client.send(init)
	initialized := client.response()!
	result := initialized['result']! as map[string]json2.Any
	capabilities := result['capabilities']! as map[string]json2.Any
	assert capabilities['${method}Provider']!.bool()
	client.send('{"jsonrpc":"2.0","method":"initialized","params":{}}')
	content := 'struct Item {}\nfn f(x Item) { use(x) }'
	opened := '{"jsonrpc":"2.0","method":"textDocument/didOpen",' +
		'"params":{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":${json2.encode(content)}}}}'
	client.send(opened)
	character := if method == 'definition' { 7 } else { 19 }
	query := '{"jsonrpc":"2.0","id":"中😀","method":' +
		'"textDocument/${method}","params":{"textDocument":' +
		'{"uri":"untitled:x"},"position":{"line":1,"character":${character}}}}'
	client.send(query)
	before := client.response()!
	assert before['id']!.str() == '中😀'
	links := before['result']! as []json2.Any
	link := links[0] as map[string]json2.Any
	assert link['targetUri']!.str() == 'untitled:x'
	selected := json2.decode[Range](link['targetSelectionRange']!.json_str())!
	assert selected == Range{Position{0, 7}, Position{0, 11}}
	changed := '// 中😀\n' + content
	edit := '{"jsonrpc":"2.0","method":"textDocument/didChange",' +
		'"params":{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[{"text":${json2.encode(changed)}}]}}'
	client.send(edit)
	client.send(query.replace('"line":1', '"line":2'))
	after := client.response()!
	updated := (after['result']! as []json2.Any)[0] as map[string]json2.Any
	shifted := json2.decode[Range](updated['targetSelectionRange']!.json_str())!
	assert shifted == Range{Position{1, 7}, Position{1, 11}}
	closed := '{"jsonrpc":"2.0","method":"textDocument/didClose",' +
		'"params":{"textDocument":{"uri":"untitled:x"}}}'
	client.send(closed)
	client.send(query)
	missing := client.response()!
	fault := missing['error']! as map[string]json2.Any
	assert fault['code']!.int() == -32602
	client.send('{"jsonrpc":"2.0","id":3,"method":"shutdown"}')
	client.response()!
	client.send('{"jsonrpc":"2.0","method":"exit"}')
	assert client.wait()! == 0
}

fn test_stdio_workspace_symbol_search_spans_open_documents() {
	mut client := Client.start()
	defer { client.close() }
	init := '{"jsonrpc":"2.0","id":1,"method":"initialize",' +
		'"params":{"capabilities":{}}}'
	client.send(init)
	initialized := client.response()!
	result := initialized['result']! as map[string]json2.Any
	capabilities := result['capabilities']! as map[string]json2.Any
	assert capabilities['workspaceSymbolProvider']!.bool()
	client.send('{"jsonrpc":"2.0","method":"initialized","params":{}}')
	for name in ['Second', 'First'] {
		open := '{"jsonrpc":"2.0","method":"textDocument/didOpen",' +
			'"params":{"textDocument":{"uri":"untitled:${name}",' +
			'"languageId":"v","version":1,"text":"struct ${name} {}"}}}'
		client.send(open)
	}
	query := '{"jsonrpc":"2.0","id":2,"method":"workspace/symbol",' +
		'"params":{"query":""}}'
	client.send(query)
	found := client.response()!
	items := found['result']! as []json2.Any
	assert items.len == 2
	first := items[0] as map[string]json2.Any
	assert first['name']!.str() == 'First'
	closed := '{"jsonrpc":"2.0","method":"textDocument/didClose",' +
		'"params":{"textDocument":{"uri":"untitled:First"}}}'
	client.send(closed)
	client.send(query)
	after := client.response()!
	remaining := after['result']! as []json2.Any
	assert remaining.len == 1
	last := remaining[0] as map[string]json2.Any
	assert last['name']!.str() == 'Second'
	client.send('{"jsonrpc":"2.0","id":3,"method":"shutdown"}')
	client.response()!
	client.send('{"jsonrpc":"2.0","method":"exit"}')
	assert client.wait()! == 0
}

fn test_stdio_local_rename_returns_versioned_edits() {
	mut client := Client.start()
	defer { client.close() }
	capabilities := '{"workspace":' +
		'{"workspaceEdit":{"documentChanges":true}}}'
	init := '{"jsonrpc":"2.0","id":1,"method":"initialize",' +
		'"params":{"capabilities":${capabilities}}}'
	client.send(init)
	initialized := client.response()!
	result := initialized['result']! as map[string]json2.Any
	providers := result['capabilities']! as map[string]json2.Any
	rename := providers['renameProvider']! as map[string]json2.Any
	assert rename['prepareProvider']!.bool()
	client.send('{"jsonrpc":"2.0","method":"initialized","params":{}}')
	open := '{"jsonrpc":"2.0","method":"textDocument/didOpen",' +
		'"params":{"textDocument":{"uri":"untitled:rename",' +
		'"languageId":"v","version":4,"text":"fn f(x int) { use(x) }"}}}'
	client.send(open)
	params := '{"textDocument":{"uri":"untitled:rename"},' +
		'"position":{"line":0,"character":5},"newName":"value"}'
	request := '{"jsonrpc":"2.0","id":2,"method":"textDocument/rename",' +
		'"params":${params}}'
	client.send(request)
	response := client.response()!
	body := json2.encode(response['result']!)
	report := json2.decode[WorkspaceEdit](body)!
	assert report.document_changes.len == 1
	change := report.document_changes[0]
	assert change.text_document.version == 4
	assert change.edits.len == 2
	assert change.edits[0].new_text == 'value'
	client.send('{"jsonrpc":"2.0","id":3,"method":"shutdown"}')
	client.response()!
	client.send('{"jsonrpc":"2.0","method":"exit"}')
	assert client.wait()! == 0
}

fn test_stdio_completion_projects_local_edits() {
	mut client := Client.start()
	defer { client.close() }
	init := '{"jsonrpc":"2.0","id":1,"method":"initialize",' +
		'"params":{"capabilities":{}}}'
	client.send(init)
	initialized := client.response()!
	result := initialized['result']! as map[string]json2.Any
	providers := result['capabilities']! as map[string]json2.Any
	completion := providers['completionProvider']! as map[string]json2.Any
	assert !completion['resolveProvider']!.bool()
	client.send('{"jsonrpc":"2.0","method":"initialized","params":{}}')
	open := '{"jsonrpc":"2.0","method":"textDocument/didOpen",' +
		'"params":{"textDocument":{"uri":"untitled:completion",' +
		'"languageId":"v","version":1,' +
		'"text":"fn f(value int) { use(va) }"}}}'
	client.send(open)
	params := '{"textDocument":{"uri":"untitled:completion"},' +
		'"position":{"line":0,"character":24}}'
	request := '{"jsonrpc":"2.0","id":2,' +
		'"method":"textDocument/completion","params":${params}}'
	client.send(request)
	response := client.response()!
	body := json2.encode(response['result']!)
	report := json2.decode[lsp.CompletionList](body)!
	assert report.items.len == 1
	assert report.items[0].label == 'value'
	assert report.items[0].text_edit.range.start.character == 22
	assert report.items[0].text_edit.range.end.character == 24
	client.send('{"jsonrpc":"2.0","id":3,"method":"shutdown"}')
	client.response()!
	client.send('{"jsonrpc":"2.0","method":"exit"}')
	assert client.wait()! == 0
}
