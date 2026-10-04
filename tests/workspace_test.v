module main

import modules.server { Silent }
import json2
import modules.lsp
import modules.project { BuildConfig, Directory, Disk, Workspace }
import modules.rpc { Payload }
import modules.testkit.protocol { Client }
import net.urllib
import os

fn test_filesystem_workspace_navigation_refresh_and_symlinks() {
	directory := @VMODROOT + '/build/workspace_${os.getpid()}'
	os.mkdir_all(directory + '/app')!
	os.mkdir_all(directory + '/lib #中')!
	defer {
		os.rmdir_all(directory) or { panic(err) }
	}
	app := directory + '/app/main.v'
	lib := directory + '/lib #中/item_linux.v'
	os.write_file(app, 'import lib\nfn f() lib.Item {}')!
	os.write_file(lib, 'pub struct Item {}')!
	os.write_file(directory + '/lib #中/item_windows.v', 'invalid')!
	os.write_file(directory + '/lib #中/item_test.v', 'invalid')!
	app_url := urllib.URL{ scheme: 'file', path: app }
	lib_url := urllib.URL{ scheme: 'file', path: lib }
	mut client := Client.start('utf-16')!
	config := BuildConfig.new(.linux, .amd64)
	directories := [
		Directory{'app', directory + '/app'},
		Directory{'lib', directory + '/lib #中'},
	]
	loaded := Workspace.read(Disk{}, config, directories)!
	client.session.install_workspace(loaded)!
	params := '{"textDocument":{"uri":${json2.encode(app_url.str())}},' +
		'"position":{"line":1,"character":11}}'
	response := client.request('textDocument/definition', params)!
	payload := response.outcome as Payload
	locations := payload.decode[[]lsp.Location]()!
	assert locations.len == 1
	assert locations[0].uri == lib_url.str()
	assert locations[0].range.start.character == 11
	id := client.store.id(app_url.str())?
	before := client.store.view(id)!
	reloaded := Workspace.read(Disk{}, config, directories)!
	client.session.install_workspace(reloaded)!
	assert client.store.view(id)! == before
	unchanged := client.request('textDocument/definition', params)!
	assert unchanged.encode() == response.encode()
	os.write_file(lib, 'struct Item {}')!
	updated := Workspace.read(Disk{}, config, directories)!
	client.session.install_workspace(updated)!
	hidden := client.request('textDocument/definition', params)!
	assert (hidden.outcome as Payload).to_json() == 'null'
	open := '{"textDocument":{"uri":${json2.encode(lib_url.str())},' +
		'"languageId":"v","version":1,"text":"pub struct Item {}"}}'
	assert client.notify('textDocument/didOpen', open)! is Silent
	overlay := client.request('textDocument/definition', params)!
	assert overlay.encode() == response.encode()
	close := '{"textDocument":{"uri":${json2.encode(lib_url.str())}}}'
	assert client.notify('textDocument/didClose', close)! is Silent
	os.rm(lib)!
	deleted := Workspace.read(Disk{}, config, directories)!
	client.session.install_workspace(deleted)!
	removed := client.request('textDocument/definition', params)!
	assert (removed.outcome as Payload).to_json() == 'null'
	os.symlink(lib, directory + '/lib #中/broken.v')!
	current := client.store.view(id)!
	if _ := Workspace.read(Disk{}, config, directories) {
		assert false
	}
	assert client.store.view(id)! == current
}
