module main

import modules.testkit.semantic
import modules.testkit.io { Memory }
import modules.project { BuildConfig, Discovery }
import modules.server { Silent }
import modules.lsp { FoldingRange }
import modules.rpc { Payload, RemoteError }
import modules.testkit.protocol { Client, FoldingModel }
import modules.text { Encoding, Snapshot }
import json2

fn test_folding_converts_columns_and_negotiates_line_only_output() {
	source := 'fn f(){/*中😀*/ call(\n  value\n)\n}\n'
	file := semantic.file(.file, Snapshot.new(source)!)!
	folds := file.folds()!
	open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":${json2.encode(source)}}}'
	params := '{"textDocument":{"uri":"untitled:x"}}'
	for name, encoding in {
		'utf-8':  Encoding.utf8
		'utf-16': .utf16
		'utf-32': .utf32
	} {
		mut client := Client.start(name)!
		client.notify('textDocument/didOpen', open)!
		response := client.request('textDocument/foldingRange', params)!
		model := FoldingModel{ source: source, encoding: encoding }
		model.report(folds, response.outcome as Payload)!
	}
	options := '{"textDocument":{"foldingRange":{"lineFoldingOnly":true}}}'
	mut client := Client.initialize(options)!
	client.notify('textDocument/didOpen', open)!
	response := client.request('textDocument/foldingRange', params)!
	payload := response.outcome as Payload
	items := payload.decode[[]FoldingRange]()!
	assert items == [FoldingRange{ start_line: 0, end_line: 2, kind: 'region' }]
	assert !payload.to_json().contains('Character')
}

fn test_folding_limits_keep_outer_regions_and_omit_unsupported_kinds() {
	source := '// one\n// two\nfn f(){\n call(\n value\n)\n}\n'
	file := semantic.file(.file, Snapshot.new(source)!)!
	folds := file.folds()!
	open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":${json2.encode(source)}}}'
	params := '{"textDocument":{"uri":"untitled:x"}}'
	capabilities := '{"textDocument":{"foldingRange":{"rangeLimit":\${limit},' +
		'"foldingRangeKind":{"valueSet":["comment"]}}}}'
	for limit in [0, 1, 2, 10] {
		options := capabilities.replace('\${limit}', limit.str())
		mut client := Client.initialize(options)!
		client.notify('textDocument/didOpen', open)!
		response := client.request('textDocument/foldingRange', params)!
		model := FoldingModel{
			source: source
			limit:  limit
			kinds:  ['comment']
		}
		model.report(folds, response.outcome as Payload)!
	}
}

fn test_line_folds_keep_code_after_comments_visible() {
	source := 'fn f(){ /*first\nsecond*/ work()\n}\n'
	options := '{"textDocument":{"foldingRange":{"lineFoldingOnly":true}}}'
	mut client := Client.initialize(options)!
	open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":${json2.encode(source)}}}'
	client.notify('textDocument/didOpen', open)!
	response := client.request('textDocument/foldingRange',
		'{"textDocument":{"uri":"untitled:x"}}')!
	items := (response.outcome as Payload).decode[[]FoldingRange]()!
	assert items == [FoldingRange{ start_line: 0, end_line: 1, kind: 'region' }]
}

fn test_folding_lifecycle_clears_stale_ranges_and_recovers_disk_content() {
	mut client := Client.start('utf-16')!
	mut memory := &Memory{
		directories: {
			'/': []string{}
		}
		contents:    {
			'/fold.v': '// disk\n// note'
		}
	}
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := []string{}
	mut workspace := client.workspace?
	workspace.loader = Discovery{ fs: memory, config: config, roots: search }
	uri := 'file:///fold.v'
	client.store.set_disk(uri, '// disk\n// note')!
	open := '{"textDocument":{"uri":"${uri}","languageId":"v",' +
		'"version":1,"text":"fn f(){\\n work()\\n}"}}'
	assert client.notify('textDocument/didOpen', open)! is Silent
	params := '{"textDocument":{"uri":"${uri}"}}'
	first := client.request('textDocument/foldingRange', params)!
	assert (first.outcome as Payload).decode[[]FoldingRange]()!.len == 1
	invalid := '{"textDocument":{"uri":"${uri}","version":2},' +
		'"contentChanges":[{}]}'
	client.notify('textDocument/didChange', invalid)!
	lost := client.request('textDocument/foldingRange', params)!
	assert (lost.outcome as RemoteError).code == -32801
	change := '{"textDocument":{"uri":"${uri}","version":3},' +
		'"contentChanges":[{"text":"fn f(){}"}]}'
	client.notify('textDocument/didChange', change)!
	fresh := client.request('textDocument/foldingRange', params)!
	assert (fresh.outcome as Payload).to_json() == '[]'
	client.notify('textDocument/didClose', params)!
	disk := client.request('textDocument/foldingRange', params)!
	items := (disk.outcome as Payload).decode[[]FoldingRange]()!
	assert items[0].kind? == 'comment'
	memory.contents.delete('/fold.v')
	client.store.remove_disk(uri)
	missing := client.request('textDocument/foldingRange', params)!
	assert (missing.outcome as RemoteError).code == -32602
	bad := client.request('textDocument/foldingRange', '{}')!
	assert (bad.outcome as RemoteError).code == -32602
}
