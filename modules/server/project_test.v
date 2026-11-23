module server

import modules.testkit.protocol
import modules.testkit.semantic
import modules.project { Module }
import modules.text { Edit }
import modules.vfs { FileId, Store }

fn test_project_groups_own_their_order_and_keep_namespaces_separate() {
	mut store := &Store{}
	content := 'struct Item {}\nfn f() Item {}'
	first := store.open('untitled:first', 1, content)!
	second := store.open('untitled:second', 1, content)!
	left := [Module[FileId]{'main', [first]}]
	right := [Module[FileId]{'main', [second]}]
	mut groups := [left, right]
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session_workspace.groups = groups
	session.documents.projects.structure++
	session.index_workspace([])!
	groups[0] = right
	for id in [first, second, first] {
		snapshot := session.documents.project(store.view(id)!)!
		definition := snapshot.definition(id, content.last_index('Item')?)?
		assert definition.target.symbol.owner.file == id
	}
}

fn test_queries_in_the_same_module_share_the_project_snapshot() {
	mut store := &Store{}
	a := store.open('untitled:first', 1, 'fn first() {}')!
	b := store.open('untitled:second', 1, 'fn second() {}')!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	inputs := [Module[FileId]{'main', [a, b]}]
	session_workspace.groups = [inputs]
	session.documents.projects.structure++
	session.index_workspace([])!
	first := session.documents.project(store.view(a)!)!
	second := session.documents.project(store.view(b)!)!
	assert voidptr(first) == voidptr(second)
	assert first.definition(a, 3) != none
	assert second.definition(b, 3) != none
}

fn test_failed_project_revision_does_not_commit_registry_changes() {
	mut store := &Store{}
	uri := 'untitled:changed'
	content := 'fn first() {}'
	id := store.open(uri, 1, content)!
	dependency := store.set_disk('file:///dependency.v', 'struct Stable {}')!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	modules := [Module[FileId]{'app', [id, dependency]}]
	session_workspace.groups = [modules]
	session.documents.projects.structure++
	session.index_workspace([])!
	before := session.documents.project(store.view(id)!)!
	edit := Edit{ text: 'fn second() {}' }
	store.change(uri, 2, [edit], .utf16)!
	store.remove_disk('file:///dependency.v')
	view := store.view(id)!
	if _ := session.documents.project(view) {
		assert false
	}
	assert session.documents.projects.cached(id)? == before
	assert before.source(id)?.view.text.content == content
	store.set_disk('file:///dependency.v', 'struct Stable {}')!
	after := session.documents.project(store.view(id)!)!
	assert after.source(id)?.view.text.content == edit.text
	assert after.definition(id, 3) != none
	assert before.definition(id, 3) != none
}

fn test_membership_change_reuses_sources_and_removes_dependencies() {
	mut store := &Store{}
	id := store.open('untitled:membership', 1, 'fn f() {}')!
	dep := store.set_disk('file:///dependency.v', 'pub struct Item {}')!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	inputs := [Module[FileId]{'app', [id]}, Module[FileId]{'dep', [dep]}]
	session_workspace.groups = [inputs]
	session.documents.projects.structure++
	session.index_workspace([])!
	view := store.view(id)!
	before := session.documents.project(view)!
	changed := [Module[FileId]{'app', [id]}]
	session_workspace.groups = [changed]
	session.documents.projects.structure++
	session.index_workspace([])!
	assert session.documents.projects.cached(id)? == before
	after := session.documents.project(view)!
	assert after.revision == before.revision
	assert after.source(dep) == none
	assert before.source(dep) != none
	assert after.source(id)? == before.source(id)?
}

fn test_project_refresh_tracks_direct_store_edits_and_preserves_old_inputs() {
	mut store := &Store{}
	app := store.open('untitled:app', 1, 'fn use(x dep.Row) {}')!
	dep := store.set_disk('file:///dep.v', 'pub struct Row {}')!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	modules := [
		Module[FileId]{'app', [app]},
		Module[FileId]{'dep', [dep]},
	]
	session_workspace.groups = [modules]
	session.documents.projects.structure++
	session.index_workspace([])!
	before := session.documents.project(store.view(app)!)!
	old := before.source(dep)?
	rows := session.documents.files.symbols(store.view(dep)!)!.items
	assert rows.map(it.name) == ['Row']
	assert session.documents.files.cached(dep) != none
	store.set_disk('file:///dep.v', 'pub struct New {}')!
	after := session.documents.project(store.view(app)!)!
	assert after.source(dep)?.view.text.content == 'pub struct New {}'
	assert before.source(dep)? == old
	assert after.source(app)?.view.revision == after.revision
	store.remove_disk('file:///dep.v')
	if _ := session.documents.project(store.view(app)!) {
		assert false
	}
	assert session.documents.projects.cached(app)? == after
}

fn test_discovery_tracks_structure_and_imports_without_a_path_ledger() {
	mut store := &Store{}
	uri := 'file:///app/main.v'
	id := store.open(uri, 1, 'import missing')!
	mut documents := Documents.new(store, protocol.Workspace{ store: store })
	modules := [Module[FileId]{'/app', [id]}]
	documents.projects.install(semantic.membership(mut store, modules)!)
	view := store.view(id)!
	documents.projects.discovered(view)
	documents.projects.project(view)!
	assert !documents.projects.needs_discovery(view)!
	changed := Edit{ text: 'import missing\nfn added() {}' }
	store.change(uri, 2, [changed], .utf16)!
	current := store.view(id)!
	assert !documents.projects.needs_discovery(current)!
	documents.projects.structure++
	assert documents.projects.needs_discovery(current)!
	documents.projects.discovered(current)
	documents.projects.project(current)!
	assert !documents.projects.needs_discovery(current)!
	store.change(uri, 3, [Edit{ text: 'import other' }], .utf16)!
	assert documents.projects.needs_discovery(store.view(id)!)!
}
