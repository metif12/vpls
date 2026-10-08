module server

import modules.project { BuildConfig, Directory, Workspace }
import modules.testkit.io { Memory }
import modules.vfs { Store }

fn workspace_files() Memory {
	directories := {
		'/app': ['main.v']
		'/lib': ['item.v', 'extra.v']
	}
	contents := {
		'/app/main.v':  'import lib\nfn f() lib.Item {}'
		'/lib/item.v':  'pub struct Item {}'
		'/lib/extra.v': 'pub struct Extra {}'
	}
	return Memory{ directories: directories, contents: contents }
}

fn test_workspace_loading_refreshes_navigation_and_retains_old_project() {
	mut fs := workspace_files()
	mut store := Store.new()
	mut session := Session.new(store)
	config := BuildConfig.new(.linux, .amd64)
	directories := [Directory{'app', '/app'}, Directory{'lib', '/lib'}]
	loaded := Workspace.read(fs, config, directories)!
	session.install_workspace(loaded)!
	app := store.id('file:///app/main.v')?
	lib := store.id('file:///lib/item.v')?
	view := store.view(app)!
	before := session.documents.project(view)!
	offset := view.text.content.index('Item')?
	assert before.definition(app, offset)?.target.symbol.owner.file == lib
	unchanged := Workspace.read(fs, config, directories)!
	session.install_workspace(unchanged)!
	reused := session.documents.project(store.view(app)!)!
	assert voidptr(reused) == voidptr(before)
	fs.contents['/lib/item.v'] = 'struct Item {}'
	updated := Workspace.read(fs, config, directories)!
	session.install_workspace(updated)!
	current := session.documents.project(store.view(app)!)!
	assert current.definition(app, offset) == none
	assert before.definition(app, offset) != none
	assert before.source(lib)?.view.text.content == 'pub struct Item {}'
	store.open('file:///lib/item.v', 1, 'pub struct Item {}')!
	opened := session.documents.project(store.view(app)!)!
	assert opened.definition(app, offset) != none
	fs.contents['/lib/item.v'] = 'struct Changed {}'
	overridden := Workspace.read(fs, config, directories)!
	session.install_workspace(overridden)!
	masked := session.documents.project(store.view(app)!)!
	assert masked.definition(app, offset) != none
	store.close('file:///lib/item.v')!
	closed := session.documents.project(store.view(app)!)!
	assert closed.definition(app, offset) == none
}

fn test_failed_workspace_refresh_preserves_disk_membership_and_cache() {
	mut fs := workspace_files()
	mut store := Store.new()
	mut session := Session.new(store)
	config := BuildConfig.new(.linux, .amd64)
	directories := [Directory{'app', '/app'}, Directory{'lib', '/lib'}]
	loaded := Workspace.read(fs, config, directories)!
	session.install_workspace(loaded)!
	app := store.id('file:///app/main.v')?
	before := store.view(app)!
	cached := session.documents.project(before)!
	fs.contents['/app/main.v'] = 'module changed'
	fs.failures['/lib/item.v'] = true
	if _ := Workspace.read(fs, config, directories) {
		assert false
	}
	assert store.view(app)! == before
	assert voidptr(session.documents.project(before)!) == voidptr(cached)
	fs.failures.clear()
	fs.contents['/lib/item.v'] = [u8(0xff)].bytestr()
	invalid := Workspace.read(fs, config, directories)!
	if _ := session.install_workspace(invalid) {
		assert false
	}
	assert store.view(app)! == before
	assert voidptr(session.documents.project(before)!) == voidptr(cached)
}

fn test_workspace_configuration_switch_deletion_and_empty_membership() {
	mut fs := workspace_files()
	fs.directories['/lib'] = ['item_linux.v', 'item_windows.v']
	fs.contents['/lib/item_linux.v'] = 'pub struct Item {}'
	fs.contents['/lib/item_windows.v'] = 'pub struct Other {}'
	mut store := Store.new()
	mut session := Session.new(store)
	config := BuildConfig.new(.linux, .amd64)
	directories := [Directory{'app', '/app'}, Directory{'lib', '/lib'}]
	loaded := Workspace.read(fs, config, directories)!
	session.install_workspace(loaded)!
	app := store.id('file:///app/main.v')?
	view := store.view(app)!
	offset := view.text.content.index('Item')?
	before := session.documents.project(view)!
	assert before.definition(app, offset) != none
	other := BuildConfig.new(.windows, .amd64)
	targeted := Workspace.read(fs, other, directories)!
	session.install_workspace(targeted)!
	switched := session.documents.project(store.view(app)!)!
	assert switched.definition(app, offset) == none
	fs.directories['/lib'] = []string{}
	deleted := Workspace.read(fs, config, directories)!
	session.install_workspace(deleted)!
	installed := session.documents.semantics.modules
	assert installed.groups[0].modules[1].files.len == 0
	content := 'struct Item {}\nfn f() Item {}'
	store.open('file:///app/main.v', 1, content)!
	cleared := Workspace.read(fs, config, [])!
	session.install_workspace(cleared)!
	empty := session.documents.project(store.view(app)!)!
	assert empty.definition(app, content.last_index('Item')?) != none
	assert store.view(app)!.text.content == content
}
