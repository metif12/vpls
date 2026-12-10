module server

import modules.analysis { ExportFile }
import modules.project { BuildConfig, Discovery }
import modules.testkit.io { Memory }
import modules.testkit.protocol { Client }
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
	mut client := Client.start('utf-16')!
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
	mut client := Client.start('utf-16')!
	mut d := &client.session.documents
	old := 'file:///pkg'
	other := old + '_extra/a.v'
	mut uris := [other]
	for i in 0 .. 128 { uris << '${old}/${i}.v' }
	for uri in uris {
		file := &FileSymbols[SymbolTable[u8]]{ uri: uri }
		d.symbols.entries.put(CachedSymbols{uri, file, 1})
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
	mut client := Client.start('utf-16')!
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
	mut client := Client.start('utf-16')!
	mut store := client.store
	local := store.set_disk('file:///deep/one.v', 'one')!
	other := store.set_disk('untitled:two', 'two')!
	event := '{"files":[{"uri":"file:///"}]}'
	assert client.notify('workspace/didDeleteFiles', event)! is Silent
	assert store.disk(local) == none
	assert store.disk(other)?.content == 'two'
}

fn test_folder_retention_prunes_disk_symbols_and_exports_by_directory() {
	mut client := Client.start('utf-16')!
	mut d := &client.session.documents
	parent := 'file:///pkg'
	child := parent + '/sub'
	d.folders = d.folders.update([parent], [])!.after
	keep := [child + '/nested/a.v', 'untitled:scratch']
	drop := [child, child + 'set/b.v', 'file:loose.v']
	mut uris := keep.clone()
	uris << drop
	for uri in uris {
		d.store.set_disk(uri, 'module sample')!
		file := &FileSymbols[SymbolTable[u8]]{ uri: uri }
		d.symbols.entries.put(CachedSymbols{uri, file, 1})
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

const did_save = 'textDocument/didSave'

fn test_save_updates_only_the_open_files_disk_snapshot() {
	mut client := Client.initialize(protocol.save_caps)!
	mut store := client.store
	uri := 'file:///pkg/item.v'
	id := store.set_disk(uri, 'old')!
	original := store.disk(id)?
	doc := '{"textDocument":{"uri":"${uri}"}'
	assert client.notify(did_save, doc + '}')! is Notification
	client.open(uri, 4, 'saved')!
	view := store.view(id)!
	assert client.notify(did_save, doc + '}')! is Silent
	assert voidptr(store.disk(id)?) == voidptr(view.text)
	assert original.content == 'old'
	committed := store.changes(0).revision
	assert client.notify(did_save, doc + '}')! is Silent
	assert store.changes(0).revision == committed
	change := '{"textDocument":{"uri":"${uri}","version":5},' +
		'"contentChanges":[{"text":"next"}]}'
	client.notify('textDocument/didChange', change)!
	assert store.disk(id)?.content == 'saved'
	visible := store.visible_revision()
	assert client.notify(did_save, doc + ',"text":""}')! is Silent
	assert store.disk(id)?.content == ''
	assert store.view(id)!.text.content == 'next'
	assert store.version(id)! == 5
	assert store.visible_revision() == visible
	for invalid in ['{}', doc + ',"text":42}', doc + ',"text":null}'] {
		assert client.notify(did_save, invalid)! is Notification
	}
	assert store.disk(id)?.content == ''
}

fn test_save_cannot_publish_a_lost_overlay_or_follow_a_retargeted_alias() {
	mut fs := workspace_files()
	path := '/lib/item.v'
	alias := 'file:///edit.v'
	fs.aliases['/edit.v'] = path
	config := BuildConfig.from_platform('linux', 'amd64')!
	source := Discovery.new(&fs, config, [])!
	mut client := Client.initialize(protocol.save_caps, source: source)!
	client.open(alias, 1, 'overlay')!
	id := client.store.id(alias)?
	doc := '{"textDocument":{"uri":"${alias}"}'
	assert client.notify(did_save, doc + '}')! is Silent
	assert client.store.disk(id)?.content == fs.contents[path]
	assert client.store.view(id)!.text.content == 'overlay'
	invalid := '{"textDocument":{"uri":"${alias}","version":2}}'
	assert client.notify('textDocument/didChange', invalid)! is Notification
	fs.contents[path] = 'persisted'
	assert client.notify(did_save, doc + '}')! is Silent
	assert client.store.disk(id)?.content == 'persisted'
	fs.failures[path] = true
	assert client.notify(did_save, doc + '}')! is Notification
	assert client.store.disk(id)?.content == 'persisted'
	assert client.notify(did_save, doc + ',"text":"saved\\n中"}')! is Silent
	assert client.store.disk(id)?.content == 'saved\n中'
	assert client.session.documents.lost[id] == 2
	fs.aliases['/edit.v'] = '/app/main.v'
	assert client.notify(did_save, doc + ',"text":"wrong"}')! is Notification
	assert client.store.disk(id)?.content == 'saved\n中'
	assert client.store.id('file:///app/main.v') == none
}

fn test_watched_changes_rewind_only_the_affected_warmed_files() {
	mut client := Client.start('utf-16')!
	mut d := &client.session.documents
	uris := ['file:///a.v', 'file:///b.v', 'file:///c.v', 'file:///d.v']
	files := uris.map(d.store.set_disk(it, 'module app')!)
	client.modules([project.Module[vfs.FileId]{'app', files}])
	client.open(uris[0], 1, 'module app')!
	client.session.prime_workspace(none)!
	graph := d.graph?
	assert graph.warmed == uris.len
	events := [uris[3], uris[0], uris[2], 'file:///bb.v']
	d.refresh_workspace(events.map(FileEvent{it, .changed}))!
	assert graph.warmed == 2
	assert d.symbols.entries.get(uris[1]) != none
	assert d.symbols.entries.get(uris[2]) == none
	client.session.prime_workspace(none)!
	assert graph.warmed == uris.len
	assert d.symbols.entries.get(uris[2]) != none
}

fn test_save_invalidates_discovery_only_for_relevant_disk_changes() {
	mut client := Client.initialize(protocol.save_caps)!
	cases := {
		'v.mod':    [1, 1, 2]
		'item.v':   [1, 1, 1]
		'data.txt': [0, 0, 0]
	}
	for name, expected in cases {
		uri := 'file:///pkg/' + name
		client.open(uri, 1, 'editor')!
		alias := 'FILE://localhost/%70kg/' + name
		doc := '{"textDocument":{"uri":"${alias}"}'
		before := client.session.documents.projects.structure
		for i, content in ['one', 'one', 'two'] {
			body := doc + ',"text":"${content}"}'
			assert client.notify(did_save, body)! is Silent
			actual := client.session.documents.projects.structure - before
			assert actual == u64(expected[i])
		}
	}
}
