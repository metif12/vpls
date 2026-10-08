module project

import modules.testkit.io { Memory }
import modules.vfs { Store }

fn test_workspace_capture_selection_install_and_refresh() {
	listing := {
		'/app': ['main.v']
		'/lib': ['item_windows.v', 'item_linux.v', 'extra.v']
	}
	contents := {
		'/app/main.v':         'import lib\nfn f() lib.Item {}'
		'/lib/item_linux.v':   'pub struct Item {}'
		'/lib/item_windows.v': 'pub struct Other {}'
		'/lib/extra.v':        'pub struct Extra {}'
	}
	mut fs := Memory{ directories: listing, contents: contents }
	directories := [Directory{'app', '/app'}, Directory{'lib', '/lib'}]
	config := BuildConfig.new(.linux, .amd64)
	loaded := Workspace.read(fs, config, directories)!
	mut store := Store.new()
	loaded_set := WorkspaceSet.new(loaded)!
	membership := loaded_set.install(mut store, empty_membership)!
	modules := membership.modules
	assert modules.map(it.path.identity()) == ['app', 'lib']
	assert modules[1].files.len == 2
	assert store.id('file:///lib/item_windows.v') == none
	app := store.id('file:///app/main.v')?
	lib := store.id('file:///lib/item_linux.v')?
	before := store.view(app)!
	assert before.revision == 1
	assert store.view(lib)!.revision == 1
	loaded_set.install(mut store, membership)!
	assert store.view(app)! == before
	fs.contents['/lib/item_linux.v'] = 'pub struct Updated {}'
	fs.directories['/lib'] = ['item_linux.v']
	updated := Workspace.read(fs, config, directories)!
	updated_set := WorkspaceSet.new(updated)!
	updated_set.install(mut store, membership)!
	assert store.view(app)!.text == before.text
	assert store.view(app)!.revision == 2
	assert store.view(lib)!.text.content == 'pub struct Updated {}'
	assert loaded.contents['file:///lib/item_linux.v'] == 'pub struct Item {}'
	extra := store.id('file:///lib/extra.v')?
	if _ := store.view(extra) {
		assert false
	}
}

fn test_workspace_rejects_incomplete_or_conflicting_inputs() {
	listing := {
		'/lib':   ['item.v']
		'/alias': ['item.v']
	}
	contents := {
		'/lib/item.v': 'struct Item {}'
	}
	aliases := {
		'/alias/item.v': '/lib/item.v'
	}
	mut fs := Memory{
		directories: listing
		contents:    contents
		aliases:     aliases
	}
	config := BuildConfig.new(.linux, .amd64)
	first := Directory{'lib', '/lib'}
	second := Directory{'other', '/alias'}
	if _ := Workspace.read(fs, config, [first, second]) {
		assert false
	}
	if _ := Workspace.read(fs, config, [first, first]) {
		assert false
	}
	for path in ['', '.', 'a..b', '../lib', 'a/b'] {
		invalid := Directory{path, '/lib'}
		Workspace.read(fs, config, [invalid]) or { continue }
		assert false
	}
	fs.failures['/lib/item.v'] = true
	if _ := Workspace.read(fs, config, [first]) {
		assert false
	}
	fs.failures.clear()
	fs.directories['/lib'] = ['../item.v']
	if _ := Workspace.read(fs, config, [first]) {
		assert false
	}
}

fn test_workspace_uris_escape_paths_and_invalid_text_is_atomic() {
	listing := {
		'/src #中': ['a %.v', 'b.v']
	}
	contents := {
		'/src #中/a %.v': 'struct Item {}'
		'/src #中/b.v':   'struct Valid {}'
	}
	mut fs := Memory{ directories: listing, contents: contents }
	config := BuildConfig.new(.linux, .amd64)
	directories := [Directory{'app', '/src #中'}]
	loaded := Workspace.read(fs, config, directories)!
	mut store := Store.new()
	loaded_set := WorkspaceSet.new(loaded)!
	membership := loaded_set.install(mut store, empty_membership)!
	uri := 'file:///src%20%23%E4%B8%AD/a%20%25.v'
	id := store.id(uri)?
	before := store.view(id)!
	fs.contents['/src #中/a %.v'] = 'struct Changed {}'
	fs.contents['/src #中/b.v'] = [u8(0xff)].bytestr()
	invalid := Workspace.read(fs, config, directories)!
	invalid_set := WorkspaceSet.new(invalid)!
	if _ := invalid_set.install(mut store, membership) {
		assert false
	}
	assert store.view(id)! == before
}
