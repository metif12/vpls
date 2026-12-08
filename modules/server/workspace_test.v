module server

import modules.analysis { ExportFile }
import modules.project { BuildConfig, Discovery }
import modules.testkit.io { Memory }
import modules.testkit.protocol
import modules.vfs { Store }
import modules.lsp { FileEvent, RenameFilesParams }
import modules.rpc { Notification, Payload }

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
	config := BuildConfig.from_platform('linux', 'amd64')!
	loader := Discovery.new(&fs, config, ['/'])!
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
	loader := Discovery.new(&fs, config, ['/'])!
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
	config := BuildConfig.from_platform('linux', 'amd64')!
	loader := Discovery.new(&fs, config, ['/'])!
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

fn test_rename_batches_invalidate_both_trees_atomically() {
	mut client := protocol.Client.start('utf-16')!
	mut store := client.store
	old := 'file:///old'
	new := 'file:///new'
	child := store.set_disk(old + '/dir/item.v', 'old')!
	target := store.set_disk(new + '/dir/item.v', 'previous')!
	adjacent := store.set_disk(old + 'er/item.v', 'stable')!
	dst := store.uri(target)!
	store.open(dst, 9, 'unsaved')!
	method := 'workspace/didRenameFiles'
	move := lsp.FileRename{old, new}
	conflict := lsp.FileRename{old, 'file:///another'}
	payload := fn (moves []lsp.FileRename) string {
		return Payload.from(RenameFilesParams{moves}).to_json()
	}
	before := client.session.documents.workspace_version()
	assert client.notify(method, payload([]))! is Silent
	noop := lsp.FileRename{old, old}
	assert client.notify(method, payload([noop]))! is Silent
	assert client.notify(method, payload([move, conflict]))! is Notification
	assert client.session.documents.workspace_version() == before
	assert store.disk(child)?.content == 'old'
	assert store.disk(target)?.content == 'previous'
	swap := [move, lsp.FileRename{new, old}]
	assert client.notify(method, payload(swap))! is Silent
	assert store.disk(child) == none
	assert store.disk(target) == none
	assert store.disk(adjacent)?.content == 'stable'
	assert store.view(target)!.text.content == 'unsaved'
	assert store.version(target)! == 9
}

fn test_directory_move_evicts_every_cached_descendant() {
	mut client := protocol.Client.start('utf-16')!
	mut d := &client.session.documents
	old := 'file:///pkg'
	other := old + '_extra/a.v'
	mut uris := [other]
	for i in 0 .. 128 { uris << '${old}/${i}.v' }
	table := &SymbolTable[u8]{}
	for uri in uris {
		d.symbols.entries.put(CachedSymbols{uri, table, 1})
		d.symbols.bytes++
		d.imports.exports.include(ExportFile{ uri: uri })
	}
	move := lsp.FileRename{old, 'file:///moved'}
	batch := Payload.from(RenameFilesParams{[move]})
	reply := client.notify('workspace/didRenameFiles', batch.to_json())!
	assert reply is Silent
	assert d.symbols.entries.len() == 1
	assert d.symbols.entries.get(other) != none
	assert d.symbols.bytes == 1
	assert d.imports.exports.header(other) != none
	for uri in uris[1..] {
		assert d.imports.exports.header(uri) == none
	}
}

fn test_create_and_delete_validate_the_entire_batch_before_invalidation() {
	mut client := protocol.Client.start('utf-16')!
	mut store := client.store
	uri := 'file:///pkg/item.v'
	id := store.set_disk(uri, 'cached')!
	item := '{"uri":"${uri}"}'
	methods := ['workspace/didCreateFiles', 'workspace/didDeleteFiles']
	before := client.session.documents.workspace_version()
	mixed := '{"files":[${item},{"uri":"untitled:foreign"}]}'
	for method in methods {
		assert client.notify(method, '{"files":[]}')! is Silent
		rejected := client.notify(method, mixed)! as Notification
		assert rejected.method == 'window/logMessage'
	}
	invalid := ['{}', '{"files":null}', '{"files":[${item},{}]}']
	for params in invalid {
		reply := client.notify(methods[0], params)! as Notification
		assert reply.method == 'window/logMessage'
	}
	assert client.session.documents.workspace_version() == before
	assert store.disk(id)?.content == 'cached'
}

fn test_file_root_event_keeps_virtual_documents() {
	mut client := protocol.Client.start('utf-16')!
	mut store := client.store
	local := store.set_disk('file:///deep/one.v', 'one')!
	other := store.set_disk('untitled:two', 'two')!
	event := '{"files":[{"uri":"file:///"}]}'
	assert client.notify('workspace/didDeleteFiles', event)! is Silent
	assert store.disk(local) == none
	assert store.disk(other)?.content == 'two'
}

fn test_folder_retention_prunes_disk_symbols_and_exports_by_directory() {
	mut client := protocol.Client.start('utf-16')!
	mut d := &client.session.documents
	parent := 'file:///pkg'
	child := parent + '/sub'
	d.folders = d.folders.update([parent], [])!.after
	keep := [child + '/nested/a.v', 'untitled:scratch']
	drop := [child, child + 'set/b.v', 'file:loose.v']
	mut uris := keep.clone()
	uris << drop
	table := &SymbolTable[u8]{}
	for uri in uris {
		d.store.set_disk(uri, 'module sample')!
		d.symbols.entries.put(CachedSymbols{uri, table, 1})
		d.symbols.bytes++
		d.imports.exports.include(ExportFile{ uri: uri })
	}
	added := lsp.WorkspaceFolder{child, 'sub'}
	removed := lsp.WorkspaceFolder{parent, 'pkg'}
	event := lsp.WorkspaceFoldersChangeEvent{[added], [removed]}
	params := lsp.DidChangeWorkspaceFoldersParams{event}
	d.change_folders(Payload.from(params))!
	assert d.symbols.bytes == u32(keep.len)
	for uri in uris {
		live := uri in keep
		assert (d.store.loaded(uri) != none) == live
		assert (d.symbols.entries.get(uri) != none) == live
		assert (d.imports.exports.header(uri) != none) == live
	}
}
