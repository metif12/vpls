module analysis

import modules.project { Module }
import modules.hir { Registry, Span }
import modules.text { Edit }
import modules.vfs { FileId, Store, View }

fn project_source(view View, mut registry Registry) Source {
	file := File.new(view.text) or { panic(err) }
	return file.source(view, mut registry) or { panic(err) }
}

fn test_project_links_pair_text_indices_and_module_inputs() {
	mut store := Store.new()
	lib := store.set_disk('file:///lib.v', 'pub struct Item {}')!
	content := 'import lib as api\nfn f[T](x T) api.Item {}'
	app := store.open('untitled:app', 1, content)!
	mut lib_registry := Registry.new(lib)
	mut app_registry := Registry.new(app)
	library := project_source(store.view(lib)!, mut lib_registry)
	client := project_source(store.view(app)!, mut app_registry)
	modules := [
		Module[Source]{'lib', [library]},
		Module[Source]{'app', [client]},
	]
	before := Project.new(client.view.revision, modules)!
	offset := content.index('Item')?
	link := before.definition(app, offset)?
	assert link.target.symbol.owner.file == lib
	assert before.source(lib)?.view.uri == 'file:///lib.v'
	assert before.definition(app, -1) == none
	assert before.definition(FileId(999), offset) == none
	store.set_disk('file:///lib.v', '// 中😀\nstruct Item {}')!
	updated := project_source(store.view(lib)!, mut lib_registry)
	reused := client.reuse(store.view(app)!)?
	assert voidptr(reused.semantics.index) == voidptr(client.semantics.index)
	inputs := [
		Module[Source]{'lib', [updated]},
		Module[Source]{'app', [reused]},
	]
	after := Project.new(reused.view.revision, inputs)!
	assert after.definition(app, offset) == none
	assert before.definition(app, offset)? == link
	store.close('untitled:app')!
	assert before.source(app)?.view.text.content == content
	assert before.definition(app, offset)? == link
}

fn test_project_construction_rejects_mixed_sources_and_revisions() {
	mut store := Store.new()
	file := store.open('untitled:input', 1, 'type Alias = int')!
	view := store.view(file)!
	parsed := File.new(view.text)!
	mut wrong := Registry.new(FileId(99))
	if _ := parsed.source(view, mut wrong) {
		assert false
	}
	mut registry := Registry.new(file)
	source := parsed.source(view, mut registry)!
	store.change(view.uri, 2, [Edit{ text: 'type Alias = bool' }], .utf16)!
	current := store.view(file)!
	assert source.reuse(current) == none
	if _ := parsed.source(current, mut registry) {
		assert false
	}
	modules := [Module[Source]{'app', [source]}]
	if _ := Project.new(current.revision, modules) {
		assert false
	}
	assert source.semantics.index.ids.len == 1
	if _ := source.range(Span{5, 4}, .utf16) {
		assert false
	}
}

fn test_project_validates_membership_and_allows_empty_modules() {
	mut store := Store.new()
	id := store.open('untitled:x', 1, 'struct Item {}')!
	view := store.view(id)!
	mut registry := Registry.new(id)
	source := project_source(view, mut registry)
	app := Module[Source]{'app', [source]}
	conflicts := [Module[Source]{'app', []}, Module[Source]{'other', [source]}]
	for other in conflicts {
		if _ := Project.new(view.revision, [app, other]) {
			assert false
		}
	}
	invalid := Module[Source]{'', [source]}
	if _ := Project.new(view.revision, [invalid]) {
		assert false
	}
	empty := Project.new(view.revision, [Module[Source]{'app', []}])!
	assert empty.revision == view.revision
	assert empty.definition(id, 0) == none
}
