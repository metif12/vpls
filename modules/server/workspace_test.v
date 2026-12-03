module server

import modules.project { BuildConfig, Discovery }
import modules.testkit.io { Memory }
import modules.testkit.protocol
import modules.vfs { Store }
import modules.lsp { FileEvent }

fn workspace_files() Memory {
	return Memory{
		directories: {
			'/':    ['app', 'lib']
			'/app': ['main.v']
			'/lib': ['item.v']
		}
		contents:    {
			'/app/main.v': 'import lib\nfn f() lib.Item {}'
			'/lib/item.v': 'pub struct Item {}'
		}
	}
}

fn test_workspace_notifications_refresh_navigation_and_keep_old_snapshots() {
	mut fs := workspace_files()
	mut store := &Store{}
	search := ['/']
	loader := Discovery{
		fs:     &fs
		config: BuildConfig.from_platform('linux', 'amd64')!
		roots:  search
	}
	provider := protocol.Workspace{ store: store, loader: loader }
	mut session := Session.new(store, provider)
	view := session.documents.view('file:///app/main.v')!
	before := session.documents.project(view)!
	app := view.id
	lib := store.id('file:///lib/item.v')?
	offset := view.text.content.index('Item')?
	assert before.definition(app, offset)?.target.symbol.owner.file == lib
	fs.contents['/lib/item.v'] = 'struct Item {}'
	event := FileEvent{'file:///lib/item.v', .changed}
	session.documents.refresh_workspace([event])!
	after := session.documents.project(store.view(app)!)!
	assert after.definition(app, offset) == none
	assert before.definition(app, offset) != none
	store.open(event.uri, 1, 'pub struct Item {}')!
	opened := session.documents.project(store.view(app)!)!
	assert opened.definition(app, offset) != none
	fs.contents['/lib/item.v'] = 'struct Changed {}'
	session.documents.refresh_workspace([event])!
	masked := session.documents.project(store.view(app)!)!
	assert masked.definition(app, offset) != none
	store.close(event.uri)!
	closed := session.documents.project(store.view(app)!)!
	assert closed.definition(app, offset) == none
}

fn test_watch_batch_reads_the_final_disk_state_of_each_file() {
	mut fs := workspace_files()
	mut store := &Store{}
	uri := 'file:///lib/item.v'
	path := '/lib/item.v'
	store.set_disk(uri, fs.contents[path])!
	config := BuildConfig.from_platform('linux', 'amd64')!
	loader := Discovery{ fs: &fs, config: config, roots: ['/'] }
	provider := protocol.Workspace{ store: store, loader: loader }
	mut session := Session.new(store, provider)
	changed := FileEvent{uri, .changed}
	deleted := FileEvent{uri, .deleted}
	fs.contents.delete(path)
	session.documents.refresh_workspace([changed, deleted])!
	id := store.id(uri)?
	assert store.disk(id) == none
	store.open(uri, 1, 'struct Overlay {}')!
	fs.contents[path] = 'struct Replacement {}'
	session.documents.refresh_workspace([deleted, FileEvent{uri, .created}])!
	assert store.disk(id)?.content == 'struct Replacement {}'
	assert store.view(id)!.text.content == 'struct Overlay {}'
}

fn test_failed_dependency_notification_preserves_inputs_and_queries() {
	mut fs := workspace_files()
	store := &Store{}
	search := ['/']
	loader := Discovery{
		fs:     &fs
		config: BuildConfig.from_platform('linux', 'amd64')!
		roots:  search
	}
	provider := protocol.Workspace{ store: store, loader: loader }
	mut session := Session.new(store, provider)
	view := session.documents.view('file:///app/main.v')!
	before := session.documents.project(view)!
	committed := store.view(view.id)!
	event := FileEvent{'file:///lib/item.v', .changed}
	fs.failures['/lib/item.v'] = true
	if _ := session.documents.refresh_workspace([event]) {
		assert false
	}
	assert store.view(view.id)! == committed
	assert voidptr(session.documents.project(committed)!) == voidptr(before)
	fs.failures.clear()
	fs.contents['/lib/item.v'] = [u8(0xff)].bytestr()
	if _ := session.documents.refresh_workspace([event]) {
		assert false
	}
	assert store.view(view.id)! == committed
	assert voidptr(session.documents.project(committed)!) == voidptr(before)
}
