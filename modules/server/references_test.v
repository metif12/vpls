module server

import modules.testkit.protocol { DocumentMethod }
import os
import modules.host { Workspaces }
import modules.lsp
import modules.project { LocalPath, Module }
import modules.rpc { Payload, RemoteError }
import modules.text { Encoding, Position }
import modules.vfs { FileId, Store }

const references = DocumentMethod{
	name:    'references'
	context: '{"includeDeclaration":true}'
}
const highlight_method = DocumentMethod{ name: 'documentHighlight' }

fn test_reference_and_highlight_protocol_uses_snapshot_unicode_coordinates() {
	mut store := &Store{}
	library := '/* 中😀 */ pub struct Item {}'
	content := '/* 中😀 */ import lib as api\n' +
		'fn f(x api.Item) api.Item { return x }'
	lib := store.set_disk('file:///ref%20lib.v', library)!
	app := store.open('untitled:ref', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	inputs := [Module[FileId]{'lib', [lib]}, Module[FileId]{'app', [app]}]
	session_workspace.groups = [inputs]
	session.documents.projects.structure++
	view := store.view(app)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		point := view.text.position(content.index('Item')?, encoding)!
		response := references.at(mut session, view.uri, point)
		locations := (response.outcome as Payload).decode[[]lsp.Location]()!
		assert locations.len == 3
		assert locations[0].uri == 'file:///ref%20lib.v'
		decl := store.view(lib)!.text
		declaration := decl.position(library.index('Item')?, encoding)!
		assert locations[0].range.start == declaration
		assert locations[1].uri == view.uri
		assert locations[1].range.start == point
		highlight := highlight_method.at(mut session, view.uri, point)
		payload := highlight.outcome as Payload
		items := payload.decode[[]lsp.DocumentHighlight]()!
		assert items.len == 2
		assert items[0].range == locations[1].range
		assert items[1].range == locations[2].range
		assert items.all(it.kind == 2)
	}
	point := view.text.position(content.index('Item')?, .utf32)!
	uses := DocumentMethod{
		...references
		context: '{"includeDeclaration":false}'
	}
	response := uses.at(mut session, view.uri, point)
	assert (response.outcome as Payload).decode[[]lsp.Location]()!.len == 2
}

fn test_reference_requests_validate_context_positions_and_lifecycle() {
	mut store := &Store{}
	store.open('untitled:ref', 1, '/* 😀 */ fn f() { f() }')!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	early := references.at(mut session, 'untitled:ref', Position{})
	assert (early.outcome as RemoteError).code == -32002
	session.state = .running
	invalid_contexts := [
		'',
		'{}',
		'{"includeDeclaration":1}',
	]
	for invalid in invalid_contexts {
		query := DocumentMethod{ ...references, context: invalid }
		response := query.at(mut session, 'untitled:ref', Position{})
		assert (response.outcome as RemoteError).code == -32602
	}
	for point in [Position{-1, 0}, Position{0, 4}] {
		response := references.at(mut session, 'untitled:ref', point)
		assert (response.outcome as RemoteError).code == -32602
	}
	empty := references.at(mut session, 'untitled:ref', Position{0, 0})
	assert (empty.outcome as Payload).decode[[]lsp.Location]()!.len == 0
	session.state = .shutdown
	late := highlight_method.at(mut session, 'untitled:ref', Position{})
	assert (late.outcome as RemoteError).code == -32600
}

fn test_references_reject_lost_dependency_synchronization_in_cached_project() {
	mut store := &Store{}
	lib := store.open('untitled:lib', 1, 'pub struct Item {}')!
	app := store.open('untitled:app', 1, 'import lib\nfn f(x lib.Item) {}')!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	inputs := [Module[FileId]{'lib', [lib]}, Module[FileId]{'app', [app]}]
	session_workspace.groups = [inputs]
	session.documents.projects.structure++
	point := Position{1, 11}
	before := references.at(mut session, 'untitled:app', point)
	assert (before.outcome as Payload).decode[[]lsp.Location]()!.len == 2
	session.documents.lost[lib] = 2
	after := references.at(mut session, 'untitled:app', point)
	assert (after.outcome as RemoteError).code == -32801
	highlight := highlight_method.at(mut session, 'untitled:app', point)
	assert (highlight.outcome as RemoteError).code == -32801
}

fn test_reference_target_switch_rechecks_excluded_homonym_projects() {
	mut store := &Store{}
	content := 'import b\npub fn find() {}\nfn use() { b.find() }'
	a := store.set_disk('untitled:a', content)!
	b := store.set_disk('untitled:b', 'pub fn find() {}')!
	c := store.set_disk('untitled:c', 'import b\nfn use() { b.find() }')!
	first := Module[FileId]{'a', [a]}
	second := Module[FileId]{'b', [b]}
	caller := Module[FileId]{'c', [c]}
	mut workspace := &protocol.Workspace{ store: store }
	workspace.groups = [[first, second], [caller, second]]
	mut session := Session.new(store, workspace)
	mut documents := &session.documents
	snapshot := documents.project(store.view(a)!)!
	options := ReferenceOptions{true, .utf16}
	query := ProjectPosition{snapshot, a, content.index('find')?}
	initial := options.execute(mut documents, query)!
	assert initial.len == 1
	assert initial[0].uri == 'untitled:a'
	assert snapshot.source(c) == none
	changed := ProjectPosition{snapshot, b, 'pub fn '.len}
	found := options.execute(mut documents, changed)!
	assert found.map(it.uri) == ['untitled:a', 'untitled:b', 'untitled:c']
	mut primed := Session.new(store, workspace)
	primed.documents.workspace()!
	subset := primed.documents.project(store.view(a)!)!
	assert subset.source(b) != none
	assert subset.source(c) == none
}

fn test_detached_peer_does_not_become_a_workspace_caller() {
	root := @VMODROOT + '/build/reference-roots-${os.getpid()}'
	for dir in ['a', 'dep', 'c'] {
		os.mkdir_all(root + '/' + dir)!
	}
	defer { os.rmdir_all(root) or { panic(err) } }
	os.write_file(root + '/v.mod', 'Module {}')!
	os.write_file(root + '/c/v.mod', "Module { base_url: '..' }")!
	definition := 'module dep\npub struct Image {}\npub fn (i Image) find() {}'
	caller := 'import dep\nfn use(x dep.Image) { x.find() }'
	other := 'module c\nfn use(x Item) { x.find() }'
	os.write_file(root + '/dep/item.v', definition)!
	os.write_file(root + '/a/item.v', caller)!
	os.write_file(root + '/c/item.v', other)!
	mut session := Session.new(&Store{}, Workspaces.system()!)
	session.state = .running
	session.documents.folders = [LocalPath(root).workspace_root()!]
	uri := 'file://' + root + '/a/item.v'
	view := session.documents.view(uri)!
	point := view.text.position(caller.index('find')?, .utf16)!
	other_uri := 'file://' + root + '/c/item.v'
	other_id := session.documents.store.open(other_uri, 1, other)!
	first := references.at(mut session, uri, point)
	assert (first.outcome as Payload).decode[[]lsp.Location]()!.len == 2
	session.documents.lost[other_id] = 2
	invalid := references.at(mut session, uri, point)
	assert (invalid.outcome as Payload).decode[[]lsp.Location]()!.len == 2
	session.documents.lost.delete(other_id)

	alias := 'module c\nimport dep\npub type Item = dep.Image'
	session.documents.store.open('file://' + root + '/c/alias.v', 1, alias)!
	warm := references.at(mut session, uri, point)
	session.documents.graph = none
	cold := references.at(mut session, uri, point)
	expected := (cold.outcome as Payload).decode[[]lsp.Location]()!
	assert expected.len == 2
	other_point := other.split_into_lines()[1].index('find')?
	from_peer := references.at(mut session, other_uri, Position{1, other_point})
	assert (from_peer.outcome as Payload).decode[[]lsp.Location]()!.len > 0
	assert (warm.outcome as Payload).decode[[]lsp.Location]()! == expected
}

fn test_multi_root_references_preserve_contextual_imports_in_a_shared_module() {
	root := os.join_path(os.temp_dir(), 'vpls-contexts-${os.getpid()}')
	defer { os.rmdir_all(root) or { panic(err) } }
	shared := root + '/shared'
	os.mkdir_all(shared)!
	contract := 'module shared\nimport dep\npub fn use(x dep.Item) {}'
	os.write_file(shared + '/item.v', contract)!
	mut folders := []string{}
	for name in ['one', 'two'] {
		path := root + '/' + name
		os.mkdir_all(path + '/dep')!
		os.write_file(path + '/v.mod', 'Module {}')!
		os.write_file(path + '/dep/item.v', 'module dep\npub struct Item {}')!
		caller := 'import shared\nfn f() { shared.use() }'
		os.write_file(path + '/main.v', caller)!
		folders << path
	}
	mut session := Session.new(&Store{}, Workspaces.system()!)
	session.state = .running
	session.documents.folders = folders.map(LocalPath(it).workspace_root()!)
	assert protocol.symbols(mut session, 'Item')!.len == 2
	for folder in folders {
		uri := 'file://' + folder + '/dep/item.v'
		result := references.at(mut session, uri, Position{1, 12})
		hits := (result.outcome as Payload).decode[[]lsp.Location]()!
		expected := [uri, 'file://' + shared + '/item.v']
		assert hits.map(it.uri) == expected.sorted()
		response := rename_in_workspace(mut session, uri, Position{1, 12}, 'Record')
		failure := response.outcome as RemoteError
		assert failure.code == -32803
		assert failure.message.contains('workspace contexts')
	}

	uri := 'file://' + folders[0] + '/main.v'
	result := rename_in_workspace(mut session, uri, Position{1, 17}, 'visit')
	edit := (result.outcome as Payload).decode[lsp.SimpleWorkspaceEdit]()!
	mut files := folders.map('file://' + it + '/main.v')
	files << 'file://' + shared + '/item.v'
	assert edit.changes.keys().sorted() == files.sorted()
	for file in files {
		ranges := edit.changes[file]
		assert ranges.len == 1
		assert ranges[0].new_text == 'visit'
	}
}

fn rename_in_workspace(mut session Session, uri string, point Position,
	name string) rpc.Response {
	document := Payload.from(lsp.DocumentIdentifier{uri}).to_json()
	position := Payload.from(point).to_json()
	value := Payload.from(name).to_json()
	params := Payload.fragments('{"textDocument":', document,
		',"position":', position, ',"newName":', value, '}')
	request := rpc.Request{i32(2), 'textDocument/rename', params}
	return session.handle(request) as rpc.Response
}
