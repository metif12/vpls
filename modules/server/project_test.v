module server

import modules.project { Membership, Module }
import modules.text { Edit }
import modules.vfs { FileId, Store }

fn test_project_groups_own_their_order_and_keep_namespaces_separate() {
	mut store := Store.new()
	content := 'struct Item {}\nfn f() Item {}'
	first := store.open('untitled:first', 1, content)!
	second := store.open('untitled:second', 1, content)!
	left := [Module[FileId]{'main', [first]}]
	right := [Module[FileId]{'main', [second]}]
	mut groups := [left, right]
	mut session := Session.new(store)
	session.set_modules(Membership.new(...groups)!)
	groups[0] = right
	for id in [first, second, first] {
		snapshot := session.documents.project(store.view(id)!)!
		definition := snapshot.definition(id, content.last_index('Item')?)?
		assert definition.target.symbol.owner.file == id
	}
}

fn test_close_restores_disk_snapshot_and_reuses_other_sources() {
	mut store := Store.new()
	uri := 'file:///closed.v'
	id := store.set_disk(uri, 'fn disk() {}')!
	other := store.set_disk('file:///stable.v', 'struct Stable {}')!
	store.open(uri, 1, 'fn overlay(value int) { use(value) }')!
	mut session := Session.new(store)
	modules := [Module[FileId]{'app', [id, other]}]
	session.set_modules(Membership.new(modules)!)
	before := session.documents.project(store.view(id)!)!
	assert before.definition(id, 3) != none
	store.close(uri)!
	session.documents.close_analysis(id)
	after := session.documents.semantics.cached?
	current := store.view(id)!
	assert after.revision == current.revision
	assert after.source(id)?.view.text.content == 'fn disk() {}'
	stable := before.source(other)?.reuse(store.view(other)!)?
	assert after.source(other)? == stable
	assert before.source(id)?.view.text.content.starts_with('fn overlay')
	assert before.definition(id, 3) != none
}

fn test_failed_project_revision_does_not_commit_registry_changes() {
	mut store := Store.new()
	uri := 'untitled:changed'
	content := 'fn first() {}'
	id := store.open(uri, 1, content)!
	dependency := store.set_disk('file:///dependency.v', 'struct Stable {}')!
	mut session := Session.new(store)
	modules := [Module[FileId]{'app', [id, dependency]}]
	session.set_modules(Membership.new(modules)!)
	before := session.documents.project(store.view(id)!)!
	registries := session.documents.semantics.registries.clone()
	edit := Edit{ text: 'fn second() {}' }
	store.change(uri, 2, [edit], .utf16)!
	store.remove_disk('file:///dependency.v')
	view := store.view(id)!
	if _ := session.documents.project(view) {
		assert false
	}
	assert session.documents.semantics.cached? == before
	assert session.documents.semantics.registries == registries
	assert before.source(id)?.view.text.content == content
	store.set_disk('file:///dependency.v', 'struct Stable {}')!
	after := session.documents.project(store.view(id)!)!
	assert after.source(id)?.view.text.content == edit.text
	assert after.definition(id, 3) != none
	assert before.definition(id, 3) != none
}
