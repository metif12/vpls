module main

import modules.server { Silent }
import json2
import modules.lsp
import modules.project { BuildConfig, Directory, Disk, Search, Workspace }
import modules.rpc { Payload }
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
	config := BuildConfig.new(.linux, .amd64)
	entry := Directory{'main', root + '/src'}
	search := Search.read(Disk{}, entry.path, [])!
	loaded := Workspace.discover(Disk{}, config, entry, search)!
	mut client := Client.start('utf-16')!
	client.session.install_workspace(loaded)!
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
	updated := Workspace.discover(Disk{}, config, entry, search)!
	client.session.install_workspace(updated)!
	masked := client.request('textDocument/definition', params)!
	assert masked.encode() == response.encode()
	close := '{"textDocument":{"uri":${json2.encode(item_url.str())}}}'
	assert client.notify('textDocument/didClose', close)! is Silent
	hidden := client.request('textDocument/definition', params)!
	assert (hidden.outcome as Payload).to_json() == 'null'
	os.symlink(root + '/missing', root + '/src/pkg/api/broken.v')!
	committed := client.store.view(id)!
	if _ := Workspace.discover(Disk{}, config, entry, search) {
		assert false
	}
	assert client.store.view(id)! == committed
	assert before.text.content == committed.text.content
	os.rm(root + '/src/pkg/api/broken.v')!
	os.write_file(app, 'import newlib as lib\nfn f() lib.Item {}')!
	missing := Workspace.discover(Disk{}, config, entry, search)!
	assert missing.dependencies[0].location is project.Missing
	client.session.install_workspace(missing)!
	os.mkdir(root + '/src/newlib')!
	os.write_file(root + '/src/newlib/item.v', 'pub struct Item {}')!
	resolved := Workspace.discover(Disk{}, config, entry, search)!
	client.session.install_workspace(resolved)!
	found := client.request('textDocument/definition', params)!
	assert (found.outcome as Payload).decode[[]lsp.Location]()!.len == 1
}
