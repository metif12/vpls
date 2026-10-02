module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.text { Edit, Encoding }
import modules.vfs { Store }

fn test_member_indices_follow_identity_when_declarations_move() {
	mut store := Store.new()
	enum_text := 'pub enum Color { red }\n'
	struct_text := 'pub struct Record { hidden int\npub:\nvalue int }\n'
	library := enum_text + struct_text
	lib := store.set_disk('file:///member-library.v', library)!
	content := 'import lib as api\nfn f() { api.Color.red\n' +
		'api.Record{value: 1}\n__offsetof(api.Record, hidden) }'
	app := store.open('untitled:members', 1, content)!
	mut lr := Registry.new(lib)
	mut ar := Registry.new(app)
	view := store.view(app)!
	dependency := store.view(lib)!
	client := File.new(view.text)!.source(view, mut ar)!
	before_lib := File.new(dependency.text)!.source(dependency, mut lr)!
	inputs := [
		Module[Source]{'app', [client]},
		Module[Source]{'lib', [before_lib]},
	]
	before := Project.new(view.revision, inputs)!
	changed := '// 中😀\n' + struct_text + enum_text
	store.set_disk(dependency.uri, changed)!
	next := store.view(lib)!
	after_lib := File.new(next.text)!.source(next, mut lr)!
	reused := client.reuse(store.view(app)!)?
	modules := [
		Module[Source]{'app', [reused]},
		Module[Source]{'lib', [after_lib]},
	]
	after := Project.new(reused.view.revision, modules)!
	queries := {
		'red\n':   'red }'
		'value:':  'value int'
		'hidden)': 'hidden int'
	}
	for query, target in queries {
		point := content.index(query)?
		old := before.definition(app, point)?
		current := after.definition(app, point)?
		assert current.target.owner == old.target.owner
		assert current.target.selection.start == changed.index(target)?
		assert old.target.selection.start == library.index(target)?
		assert before.definition(app, point)? == old
	}
	member := after.definition(app, content.index('value:')?)?
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		range := after_lib.range(member.target.selection, encoding)!
		point := after_lib.view.text.offset(range.start, encoding)!
		assert point == changed.index('value int')?
	}
}

fn test_member_visibility_edits_preserve_layout_access_and_old_snapshots() {
	mut store := Store.new()
	library := 'pub struct Record { pub:\nvalue int }'
	lib := store.set_disk('file:///visible-member.v', library)!
	content := 'import lib as api\nfn f() { api.Record{value: 1}\n' +
		'__offsetof(api.Record, value) }'
	app := store.open('untitled:member-visibility', 1, content)!
	mut ar := Registry.new(app)
	mut lr := Registry.new(lib)
	view := store.view(app)!
	dependency := store.view(lib)!
	client := File.new(view.text)!.source(view, mut ar)!
	imported := File.new(dependency.text)!.source(dependency, mut lr)!
	inputs := [
		Module[Source]{'app', [client]},
		Module[Source]{'lib', [imported]},
	]
	old := Project.new(view.revision, inputs)!
	point := content.index('value:')?
	link := old.definition(app, point)?
	changed := library.replace('pub:', 'mut:')
	store.set_disk(dependency.uri, changed)!
	updated := store.view(lib)!
	hidden := File.new(updated.text)!.source(updated, mut lr)!
	reused := client.reuse(store.view(app)!)?
	modules := [
		Module[Source]{'app', [reused]},
		Module[Source]{'lib', [hidden]},
	]
	current := Project.new(reused.view.revision, modules)!
	assert current.definition(app, point) == none
	layout := current.definition(app, content.index('value)')?)?
	assert layout.target.selection.start == changed.index('value int')?
	assert old.definition(app, point)? == link
	store.close(view.uri)!
	assert old.definition(app, point)? == link
}

fn test_constructor_edits_do_not_resolve_labels_without_a_known_type() {
	mut store := Store.new()
	content := 'struct Record { value int }\nfn f() { Record{value: 1} }'
	id := store.open('untitled:member-edit', 1, content)!
	mut registry := Registry.new(id)
	view := store.view(id)!
	before := File.new(view.text)!.source(view, mut registry)!
	inputs := [Module[Source]{'app', [before]}]
	old := Project.new(view.revision, inputs)!
	point := content.index('value:')?
	link := old.definition(id, point)?
	changed := content.replace('Record{value:', 'Record := 1\nRecord{value:')
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	next := store.view(id)!
	after := File.new(next.text)!.source(next, mut registry)!
	modules := [Module[Source]{'app', [after]}]
	current := Project.new(next.revision, modules)!
	assert current.definition(id, changed.index('value:')?) == none
	assert old.definition(id, point)? == link
}
