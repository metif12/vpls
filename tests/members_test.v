module main

import modules.analysis { Project }
import modules.project { Module }
import modules.text { Edit, Encoding }
import modules.vfs { FileId, Store }

fn test_member_indices_rebind_when_declaration_generations_change() {
	mut store := &Store{}
	enum_text := 'pub enum Color { red }\n'
	struct_text := 'pub struct Record { hidden int\npub:\nvalue int }\n'
	library := enum_text + struct_text
	lib := store.set_disk('file:///member-library.v', library)!
	content := 'import lib as api\nfn f() { api.Color.red\n' +
		'api.Record{value: 1}\n__offsetof(api.Record, hidden) }'
	app := store.open('untitled:members', 1, content)!
	mut files := analysis.Files.new(store)
	view := store.view(app)!
	dependency := store.view(lib)!
	inputs := [
		Module[FileId]{'app', [app]},
		Module[FileId]{'lib', [lib]},
	]
	before := files.snapshot(inputs, none)!
	changed := '// 中😀\n' + struct_text + enum_text
	store.set_disk(dependency.uri, changed)!
	next := store.view(lib)!
	after_lib := files.source(next)!
	after := files.snapshot(inputs, none)!
	queries := {
		'red\n':   'red }'
		'value:':  'value int'
		'hidden)': 'hidden int'
	}
	for query, target in queries {
		point := content.index(query)?
		old := before.definition(app, point)?
		current := after.definition(app, point)?
		assert current.target.symbol.owner != old.target.symbol.owner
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
	mut store := &Store{}
	library := 'pub struct Record { pub:\nvalue int }'
	lib := store.set_disk('file:///visible-member.v', library)!
	content := 'import lib as api\nfn f() { api.Record{value: 1}\n' +
		'__offsetof(api.Record, value) }'
	app := store.open('untitled:member-visibility', 1, content)!
	mut files := analysis.Files.new(store)
	view := store.view(app)!
	dependency := store.view(lib)!
	inputs := [
		Module[FileId]{'app', [app]},
		Module[FileId]{'lib', [lib]},
	]
	old := files.snapshot(inputs, none)!
	point := content.index('value:')?
	link := old.definition(app, point)?
	changed := library.replace('pub:', 'mut:')
	store.set_disk(dependency.uri, changed)!
	current := files.snapshot(inputs, none)!
	assert current.definition(app, point) == none
	layout := current.definition(app, content.index('value)')?)?
	assert layout.target.selection.start == changed.index('value int')?
	assert old.definition(app, point)? == link
	store.close(view.uri)!
	assert old.definition(app, point)? == link
}

fn test_constructor_edits_do_not_resolve_labels_without_a_known_type() {
	mut store := &Store{}
	content := 'struct Record { value int }\nfn f() { Record{value: 1} }'
	id := store.open('untitled:member-edit', 1, content)!
	mut registry := analysis.Files.new(store)
	view := store.view(id)!
	inputs := [Module[FileId]{'app', [id]}]
	old := registry.snapshot(inputs, none)!
	point := content.index('value:')?
	link := old.definition(id, point)?
	changed := content.replace('Record{value:', 'Record := 1\nRecord{value:')
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	current := registry.snapshot(inputs, none)!
	assert current.definition(id, changed.index('value:')?) == none
	assert old.definition(id, point)? == link
}

fn test_object_field_links_follow_dependency_types_and_visibility_edits() {
	mut store := &Store{}
	library := 'pub struct Record { pub:\nfield int }'
	lib := store.set_disk('file:///object-library.v', library)!
	content := 'import lib as api\nfn f(input api.Record) {\n' +
		'input.field\nitem := api.Record{}\nitem.field\n' +
		'cb := fn [item] () { item.field } }'
	app := store.open('untitled:objects', 1, content)!
	mut files := analysis.Files.new(store)
	view := store.view(app)!
	dependency := store.view(lib)!
	inputs := [
		Module[FileId]{'app', [app]},
		Module[FileId]{'lib', [lib]},
	]
	before := files.snapshot(inputs, none)!
	changed := '// 中😀\n' + library.replace('pub:', 'mut:')
	store.set_disk(dependency.uri, changed)!
	after := files.snapshot(inputs, none)!
	queries := ['field\nitem', 'field\ncb', 'field }']
	for query in queries {
		point := content.index(query)?
		old := before.definition(app, point)?
		assert old.target.symbol.owner.file == lib
		assert old.target.selection.start == library.index('field int')?
		assert after.definition(app, point) == none
		assert before.definition(app, point)? == old
	}
	store.close(view.uri)!
	assert before.definition(app, content.index('field }')?) != none
}

fn test_capture_edits_and_parameter_types_invalidate_only_new_snapshots() {
	mut store := &Store{}
	content := 'struct First { value int }\nstruct Second { value int }\n' +
		'fn f(input First) { cb := fn [input] () { input.value } }'
	id := store.open('untitled:capture-types', 1, content)!
	mut registry := analysis.Files.new(store)
	view := store.view(id)!
	source := registry.source(view)!
	inputs := [Module[FileId]{'app', [id]}]
	before := registry.snapshot(inputs, none)!
	point := content.index('value }')?
	original := before.definition(id, point)?
	changed := content.replace('input First', 'input Second')
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	after := registry.snapshot(inputs, none)!
	current := after.definition(id, changed.index('value }')?)?
	assert current.target.symbol.owner != original.target.symbol.owner
	assert current.target.selection.start == content.last_index('value int')?
	assert before.definition(id, point)? == original
	uncaptured := changed.replace('[input]', '[]')
	store.change(view.uri, 3, [Edit{ text: uncaptured }], .utf16)!
	final_snapshot := registry.snapshot(inputs, none)!
	assert final_snapshot.definition(id, uncaptured.index('value }')?) == none
	assert after.definition(id, changed.index('value }')?)? == current
}

fn test_field_and_return_type_edits_rebind_value_flows_in_new_snapshots() {
	mut store := &Store{}
	library := 'struct Leaf { pub: value int }\n' +
		'struct Other { pub: value int }\n' +
		'pub struct Branch { pub: leaf Leaf }\n' +
		'pub struct Alternate { pub: leaf Other }\n' +
		'pub fn make() Branch { return Branch{} }'
	lib := store.set_disk('file:///value-flow-library.v', library)!
	content := 'import lib as api\nfn f(seed api.Branch) {\n' +
		'copy := (seed)\ncopy.leaf.value\n' +
		'local := &(api.Branch{})\nlocal.leaf.value\n' +
		'produced := api.make()\nproduced.leaf.value\n' +
		'(api.make()).leaf.value\n' +
		'cb := fn [produced] () { produced.leaf.value } }'
	app := store.open('untitled:value-flows', 1, content)!
	mut files := analysis.Files.new(store)
	view := store.view(app)!
	dependency := store.view(lib)!
	inputs := [
		Module[FileId]{'app', [app]},
		Module[FileId]{'lib', [lib]},
	]
	before := files.snapshot(inputs, none)!
	fields := library.replace('leaf Leaf', 'leaf Other')
	changed := '// 中😀\n' + fields.replace('make() Branch', 'make() Alternate')
	store.set_disk(dependency.uri, changed)!
	after := files.snapshot(inputs, none)!
	queries := [
		'value\nlocal',
		'value\nproduced',
		'value\n(api',
		'value\ncb',
		'value }',
	]
	target := changed.last_index('value int')?
	for query in queries {
		point := content.index(query)?
		old := before.definition(app, point)?
		current := after.definition(app, point)?
		assert old.target.symbol.owner.file == lib
		assert current.target.symbol.owner.file == lib
		assert old.target.symbol.owner != current.target.symbol.owner
		assert old.target.selection.start == library.index('value int')?
		assert current.target.selection.start == target
		assert before.definition(app, point)? == old
	}
	store.close(view.uri)!
	assert after.definition(app, content.index('value }')?) != none
}

fn test_initializer_edits_remove_dependent_copy_and_capture_types() {
	mut store := &Store{}
	content := 'struct Row { value int }\n' +
		'fn make() Row { return Row{} }\nfn f() {\n' +
		'source := make()\ncopy := (source)\n' +
		'cb := fn [copy] () { copy.value } }'
	id := store.open('untitled:copy-edit', 1, content)!
	mut registry := analysis.Files.new(store)
	view := store.view(id)!
	source := registry.source(view)!
	inputs := [Module[FileId]{'app', [id]}]
	before := registry.snapshot(inputs, none)!
	point := content.index('value }')?
	original := before.definition(id, point)?
	changed := content.replace('source := make()', 'source := 0')
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	after := registry.snapshot(inputs, none)!
	assert after.definition(id, changed.index('value }')?) == none
	assert before.definition(id, point)? == original
	local := after.definition(id, changed.index('copy.value')?)?
	assert local.target.selection.start == changed.index('copy :=')?
}

struct LibraryHistory {
	app       FileId
	lib       FileId
	snapshots []&Project
}

fn LibraryHistory.read(content string, versions []string) !LibraryHistory {
	mut store := &Store{}
	lib_uri := 'file:///lib.v'
	app_uri := 'untitled:members'
	lib := store.set_disk(lib_uri, versions[0])!
	app := store.open(app_uri, 1, content)!
	inputs := [Module[FileId]{'app', [app]}, Module[FileId]{'lib', [lib]}]
	mut files := analysis.Files.new(store)
	mut snapshots := []&Project{cap: versions.len}
	for library in versions {
		store.set_disk(lib_uri, library)!
		snapshots << files.snapshot(inputs, none)!
	}
	store.close(app_uri)!
	return LibraryHistory{app, lib, snapshots}
}

fn test_container_and_error_shapes_belong_to_their_snapshots() {
	declarations := 'struct Row { pub: value int }\n' +
		'struct Other { pub: value int }\n'
	typed := 'pub struct Batch { pub: pointer &Row\nrows []Row\n' +
		'fixed [3]Row\nmapped map[string]Row\nmaybe ?Row }\n' +
		'pub fn fetch() ![]Row {}'
	bare := 'pub struct Batch { pub: pointer Row\nrows Row\n' +
		'fixed Row\nmapped Row\nmaybe Row }\npub fn fetch() ?[]Row {}'
	libraries := [
		declarations + typed,
		'/*中😀*/ ' + declarations + typed.replace('Row', 'Other'),
		declarations + bare,
	]
	forms := [
		'(*batch.pointer).value',
		'batch.rows[0].value',
		'batch.fixed[0].value',
		"batch.mapped['key'].value",
		'batch.maybe?.value',
		'api.fetch()![0].value',
	]
	content := 'import lib as api\nfn f(batch api.Batch) {\n' +
		forms.join('\n') + '\n}'
	history := LibraryHistory.read(content, libraries)!
	first := libraries[0].index('value int')?
	second := libraries[1].last_index('value int')?
	for form in forms {
		point := content.index(form)? + form.last_index('value')?
		before := history.snapshots[0].definition(history.app, point)?
		after := history.snapshots[1].definition(history.app, point)?
		assert before.target.symbol.owner.file == history.lib
		assert after.target.symbol.owner.file == history.lib
		assert before.target.selection.start == first
		assert after.target.selection.start == second
		assert before.target.symbol.owner != after.target.symbol.owner
		assert history.snapshots[2].definition(history.app, point) == none
		assert history.snapshots[0].definition(history.app, point)? == before
	}
}

fn test_method_and_interface_edits_preserve_previous_snapshot_results() {
	declarations := 'struct First { pub: number int }\n' +
		'struct Second { pub: number int }\n'
	api := 'pub struct Store {}\n' +
		'pub interface Reader { item First\nread() First }\n' +
		'pub fn (s Store) read() First {}\n' +
		'pub fn Store.make() First {}'
	renamed := api.replace('read', 'removed').replace('make', 'gone')
	removed := renamed.replace('item First', 'item int')
	versions := [
		declarations + api,
		'/*中😀*/ ' + declarations + api.replace('First', 'Second'),
		declarations + removed,
	]
	forms := [
		'store.read().number',
		'api.Store.make().number',
		'reader.item.number',
		'reader.read().number',
		'cb := store.read\nfn [cb] () { cb().number }',
	]
	content := 'import lib as api\n' +
		'fn f(store api.Store, reader api.Reader) {\n' +
		forms.join('\n') + '\n}'
	history := LibraryHistory.read(content, versions)!
	first := versions[0].index('number int')?
	second := versions[1].last_index('number int')?
	for form in forms {
		point := content.index(form)? + form.last_index('number')?
		old := history.snapshots[0].definition(history.app, point)?
		changed := history.snapshots[1].definition(history.app, point)?
		assert old.target.selection.start == first
		assert changed.target.selection.start == second
		assert old.target.symbol.owner.file == history.lib
		assert changed.target.symbol.owner.file == history.lib
		assert history.snapshots[2].definition(history.app, point) == none
		assert history.snapshots[0].definition(history.app, point)? == old
	}
}

fn test_alias_edits_rebind_shapes_cycles_and_keep_old_snapshots() {
	declarations := 'struct First { pub: number int }\n' +
		'struct Second { pub: number int }\n'
	aliases := 'pub type Alias = First\npub type Chain = Alias\n' +
		'pub fn make() Chain {}'
	versions := [
		declarations + aliases,
		'/*中😀*/ ' + declarations + aliases.replace('= First', '= Second'),
		declarations + aliases.replace('= First', '= []First'),
		declarations + aliases.replace('= First', '= Chain'),
		declarations + aliases.replace('= First', '= Missing'),
	]
	forms := [
		'x.number',
		'api.make().number',
		'copy := x\nfn [copy] () { copy.number }',
	]
	content := 'import lib as api\nfn f(x api.Chain) {\n' +
		forms.join('\n') + '\nx[0].number\n}'
	history := LibraryHistory.read(content, versions)!
	first := versions[0].index('number int')?
	second := versions[1].last_index('number int')?
	for form in forms {
		point := content.index(form)? + form.last_index('number')?
		old := history.snapshots[0].definition(history.app, point)?
		changed := history.snapshots[1].definition(history.app, point)?
		assert old.target.selection.start == first
		assert changed.target.selection.start == second
		assert history.snapshots[2].definition(history.app, point) == none
		assert history.snapshots[3].definition(history.app, point) == none
		assert history.snapshots[4].definition(history.app, point) == none
		assert history.snapshots[0].definition(history.app, point)? == old
	}
	point := content.last_index('number')?
	assert history.snapshots[0].definition(history.app, point) == none
	assert history.snapshots[1].definition(history.app, point) == none
	link := history.snapshots[2].definition(history.app, point)?
	assert link.target.selection.start == versions[2].index('number int')?
	assert history.snapshots[3].definition(history.app, point) == none
	assert history.snapshots[4].definition(history.app, point) == none
}

fn test_embedding_edits_rebind_edges_visibility_and_preserve_snapshots() {
	declarations := 'struct First { pub: number int }\n' +
		'struct Second { pub: number int }\n'
	versions := [
		declarations + 'pub struct Outer { First }',
		'/*中😀*/ ' + declarations + 'pub struct Outer { Second }',
		declarations + 'pub struct Outer { First\nSecond }',
		declarations + 'pub struct Outer { &Outer }',
		declarations + 'pub struct Outer { Missing }',
		declarations.replace('pub:', '') + 'pub struct Outer { First }',
	]
	content := 'import lib as api\nfn f(x api.Outer) { x.number }'
	history := LibraryHistory.read(content, versions)!
	point := content.index('number')?
	original := history.snapshots[0].definition(history.app, point)?
	assert original.target.selection.start == versions[0].index('number int')?
	changed := history.snapshots[1].definition(history.app, point)?
	second := versions[1].last_index('number int')?
	assert changed.target.selection.start == second
	for snapshot in history.snapshots[2..] {
		assert snapshot.definition(history.app, point) == none
	}
	assert history.snapshots[0].definition(history.app, point)? == original
	assert history.snapshots[1].definition(history.app, point)? == changed
}
