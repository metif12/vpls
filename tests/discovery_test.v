module main

import modules.server { Silent }
import json2
import modules.lsp
import modules.rpc { Payload, RemoteError }
import modules.testkit.protocol { Client }
import net.urllib
import os

fn test_discovered_project_navigation_refresh_and_failed_capture() {
	root := @VMODROOT + '/build/discovery_${os.getpid()} #中'
	os.mkdir_all(root + '/src/pkg/api')!
	defer {
		os.rmdir_all(root) or { panic(err) }
	}
	manifest := "Module { name: 'application' base_url: 'src' }"
	os.write_file(root + '/v.mod', manifest)!
	app := root + '/src/main.v'
	item := root + '/src/pkg/api/item.v'
	os.write_file(app, 'import pkg.api as lib\nfn f() lib.Item {}')!
	os.write_file(item, 'pub struct Item {}')!
	root_url := urllib.URL{ scheme: 'file', path: root }
	mut client := Client.workspace(root_url.str())!
	app_url := urllib.URL{ scheme: 'file', path: app }
	item_url := urllib.URL{ scheme: 'file', path: item }
	params := '{"textDocument":{"uri":${json2.encode(app_url.str())}},' +
		'"position":{"line":1,"character":11}}'
	response := client.request('textDocument/definition', params)!
	locations := (response.outcome as Payload).decode[[]lsp.Location]()!
	assert locations.len == 1
	assert locations[0].uri == item_url.str()
	id := client.store.id(app_url.str())?
	before := client.store.view(id)!
	open := '{"textDocument":{"uri":${json2.encode(item_url.str())},' +
		'"languageId":"v","version":1,"text":"pub struct Item {}"}}'
	assert client.notify('textDocument/didOpen', open)! is Silent
	os.write_file(item, 'struct Item {}')!
	changed := '{"changes":[{"uri":${json2.encode(item_url.str())},"type":2}]}'
	client.notify('workspace/didChangeWatchedFiles', changed)!
	masked := client.request('textDocument/definition', params)!
	assert masked.encode() == response.encode()
	close := '{"textDocument":{"uri":${json2.encode(item_url.str())}}}'
	assert client.notify('textDocument/didClose', close)! is Silent
	hidden := client.request('textDocument/definition', params)!
	assert (hidden.outcome as Payload).to_json() == 'null'
	broken_path := root + '/src/pkg/api/broken.v'
	os.write_file(broken_path, [u8(0xff)].bytestr())!
	current_id := client.store.id(app_url.str())?
	committed := client.store.view(current_id)!
	broken_url := urllib.URL{ scheme: 'file', path: broken_path }
	broken := '{"changes":[{"uri":${json2.encode(broken_url.str())},"type":1}]}'
	result := client.notify('workspace/didChangeWatchedFiles', broken)!
	assert result is Silent
	invalid := client.request('textDocument/definition', params)!
	assert invalid.outcome is RemoteError
	assert client.store.view(current_id)! == committed
	assert before.text.content == committed.text.content
	os.rm(broken_path)!
	os.write_file(app, 'import newlib as lib\nfn f() lib.Item {}')!
	app_uri := json2.encode(app_url.str())
	changed_app := '{"changes":[{"uri":${app_uri},"type":2}]}'
	client.notify('workspace/didChangeWatchedFiles', changed_app)!
	missing := client.request('textDocument/definition', params)!
	assert (missing.outcome as Payload).to_json() == 'null'
	os.mkdir(root + '/src/newlib')!
	os.write_file(root + '/src/newlib/item.v', 'pub struct Item {}')!
	new_url := urllib.URL{ scheme: 'file', path: root + '/src/newlib/item.v' }
	created := '{"changes":[{"uri":${json2.encode(new_url.str())},"type":1}]}'
	client.notify('workspace/didChangeWatchedFiles', created)!
	found := client.request('textDocument/definition', params)!
	assert (found.outcome as Payload).decode[[]lsp.Location]()!.len == 1
}

fn test_new_overlay_changes_membership_without_disk_events() {
	root := os.join_path(os.temp_dir(), 'vpls-overlay-input-${os.getpid()}')
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or { panic(err) } }
	os.write_file(root + '/v.mod', 'Module {}')!
	os.write_file(root + '/main.v', 'fn main() { added() }')!
	url := urllib.URL{ scheme: 'file', path: root }
	uri := url.str()
	mut client := Client.workspace(uri)!
	params := '{"textDocument":{"uri":"${uri}/main.v"},' +
		'"position":{"line":0,"character":12}}'
	before := client.request('textDocument/definition', params)!
	assert (before.outcome as Payload).to_json() == 'null'
	opened := '{"textDocument":{"uri":"${uri}/new.v",' +
		'"languageId":"v","version":1,"text":"fn added() {}"}}'
	assert client.notify('textDocument/didOpen', opened)! is Silent
	found := client.request('textDocument/definition', params)!
	locations := (found.outcome as Payload).decode[[]lsp.Location]()!
	assert locations.len == 1
	assert locations[0].uri == '${uri}/new.v'
	assert locations[0].range.start.character == 3
	assert locations[0].range.end.character == 8
	assert !os.exists(root + '/new.v')
	closed := '{"textDocument":{"uri":"${uri}/new.v"}}'
	assert client.notify('textDocument/didClose', closed)! is Silent
	after := client.request('textDocument/definition', params)!
	assert (after.outcome as Payload).to_json() == 'null'
}

fn test_manifest_member_changes_update_symbols_and_reverse_dependencies() {
	base := os.join_path(os.temp_dir(), 'vpls-members-${os.getpid()}')
	defer { os.rmdir_all(base) or { panic(err) } }
	root := base + '/app'
	api := root + '/api'
	tool := base + '/tools/cli'
	os.mkdir_all(api)!
	os.mkdir_all(tool)!
	manifest := root + '/v.mod'
	os.write_file(manifest, "Module { workspaces: ['../tools/*'] }")!
	os.write_file(tool + '/v.mod', "Module { workspaces: ['../../app'] }")!
	os.write_file(root + '/main.v', 'import api\nfn main() { _ = api.Item{} }')!
	os.write_file(api + '/api.v', 'module api\npub struct Item {}')!
	os.write_file(tool + '/cli.v', 'import app.api\nfn tool(x api.Item) {}')!
	uri := urllib.URL{ scheme: 'file', path: root }.str()
	member := urllib.URL{ scheme: 'file', path: tool + '/cli.v' }.str()
	mut client := Client.workspace(uri)!
	document := uri + '/api/api.v'
	query := '{"textDocument":{"uri":"${document}"},' +
		'"position":{"line":1,"character":11},' +
		'"context":{"includeDeclaration":true}}'
	method := 'textDocument/references'
	before := client.request(method, query)!
	hits := (before.outcome as Payload).decode[[]lsp.Location]()!
	expected := [document, uri + '/main.v', member].sorted()
	assert hits.map(it.uri) == expected
	needle := '{"query":"tool"}'
	response := client.request('workspace/symbol', needle)!
	rows := (response.outcome as Payload).decode[[]lsp.SymbolInformation]()!
	assert rows.map(it.location.uri) == [member]
	os.write_file(manifest, 'Module {}')!
	event := '{"changes":[{"uri":"${uri}/v.mod","type":2}]}'
	client.notify('workspace/didChangeWatchedFiles', event)!
	after := client.request(method, query)!
	remaining := (after.outcome as Payload).decode[[]lsp.Location]()!
	assert remaining == hits.filter(it.uri != member)
	removed := client.request('workspace/symbol', needle)!
	assert (removed.outcome as Payload).to_json() == '[]'
}
