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
	assert voidptr(reused.index) == voidptr(client.index)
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
	assert source.index.ids.len == 1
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

fn test_project_defers_bodies_and_keeps_one_query_file() {
	mut store := Store.new()
	first := 'fn first(value int) int { return value }'
	second := 'fn second(value int) int { return value }'
	a := store.set_disk('file:///first.v', first)!
	b := store.set_disk('file:///second.v', second)!
	mut left := Registry.new(a)
	mut right := Registry.new(b)
	one := project_source(store.view(a)!, mut left)
	two := project_source(store.view(b)!, mut right)
	modules := [Module[Source]{'app', [one, two]}]
	snapshot := Project.new(one.view.revision, modules)!
	assert snapshot.bound == none
	assert snapshot.occurrences == none
	point := first.last_index('value')?
	link := snapshot.definition(a, point)?
	bound := snapshot.bound?
	assert bound.source.view.id == a
	assert snapshot.references(a, point, true).len() == 2
	memo := snapshot.occurrences?
	uses := snapshot.references(a, point, false)
	assert uses.uses.data == memo.found.uses.data
	assert snapshot.occurrences?.symbol == memo.symbol
	cached := snapshot.bound?
	cached_body := cached.semantics.bodies[0].body
	original_body := bound.semantics.bodies[0].body
	assert voidptr(cached_body) == voidptr(original_body)
	assert snapshot.definition(b, second.last_index('value')?) != none
	assert snapshot.bound?.source.view.id == b
	assert bound.definition_at(point)? == link
	assert snapshot.definition(a, point)? == link
}

fn test_project_revision_reuses_declarations_and_rebinds_current_positions() {
	mut store := Store.new()
	uri := 'file:///revision.v'
	content := 'struct Row {}\nfn make(value Row) Row { return value }'
	id := store.open(uri, 1, content)!
	mut registry := Registry.new(id)
	source := project_source(store.view(id)!, mut registry)
	initial := [Module[Source]{'app', [source]}]
	before := Project.new(source.view.revision, initial)!
	point := content.last_index('value')?
	old := before.definition(id, point)?
	edit := Edit{ text: '// changed\n' + content }
	store.change(uri, 2, [edit], .utf16)!
	updated := project_source(store.view(id)!, mut registry)
	modules := [Module[Source]{'app', [updated]}]
	after := before.revise(updated.view.revision, modules)!
	cold := Project.new(updated.view.revision, modules)!
	assert after.bound?.source.view.revision == before.revision
	shift := '// changed\n'.len
	expected := cold.definition(id, point + shift)?
	assert after.definition(id, point + shift)? == expected
	assert after.hover(id, point + shift)?.signature() == 'parameter value Row'
	old_body := before.bound?.semantics.bodies[0].body
	assert voidptr(after.bound?.semantics.bodies[0].body) == voidptr(old_body)
	assert before.definition(id, point)? == old
	assert before.source(id)?.view.text.content == content
	assert before.definition(FileId(999), 0) == none
}

fn test_local_queries_lower_one_function_and_share_open_syntax() {
	mut store := Store.new()
	uri := 'untitled:regions'
	content := 'fn first(value int) int { return value }\n' +
		'fn second(value int) int { return value }\n' +
		'fn call() { first(1)\nsecond(2) }'
	id := store.open(uri, 1, content)!
	parsed := File.new(store.view(id)!.text)!
	mut registry := Registry.new(id)
	source := parsed.source(store.view(id)!, mut registry)!
	modules := [Module[Source]{'app', [source]}]
	snapshot := Project.new(source.view.revision, modules)!
	first := content.index('return value')? + 7
	second := content.last_index('return value')? + 7
	assert snapshot.definition(id, first)?.target.selection.start == 9
	before := snapshot.bound?
	assert voidptr(before.source.syntax?) == voidptr(parsed.syntax)
	assert before.semantics.bodies.len == 1
	first_owner := before.semantics.bodies[0].owner
	assert source.index.item(first_owner)?.names == ['first']
	assert snapshot.definition(id, second) != none
	after := snapshot.bound?
	assert voidptr(after.source.syntax?) == voidptr(parsed.syntax)
	assert after.semantics.bodies.len == 1
	second_owner := after.semantics.bodies[0].owner
	assert source.index.item(second_owner)?.names == ['second']
	assert before.definition_at(first) != none
	assert after.definition_at(first) == none
	uses := snapshot.references(id, content.index('first(1)')?, true)
	assert uses.len() == 2
	assert uses.get(0).range.start == content.index('first(')?
	assert uses.get(1).range.start == content.index('first(1)')?
}

fn test_region_queries_equal_full_binding_at_every_identifier() {
	mut store := Store.new()
	content := 'struct Box[T] { value T\nother T = make[T]() }\n' +
		'fn make[T]() T { return T{} }\n' +
		'const handler = fn (n int) int { return n }\n' +
		'enum Mode { first\nsecond = int(first) + 1 }\n' +
		'__global ( total int = handler(1) )\n' +
		'$if linux { fn use[T](x Box[T]) T { return x.value } }\n'
	id := store.open('untitled:all-regions', 1, content)!
	parsed := File.new(store.view(id)!.text)!
	mut registry := Registry.new(id)
	source := parsed.source(store.view(id)!, mut registry)!
	modules := [Module[Source]{'app', [source]}]
	snapshot := Project.new(source.view.revision, modules)!
	whole := source.index.source(parsed.syntax.tree.root())!
	bindings := snapshot.world.bind_source(whole)!
	mut tokens := parsed.syntax.tree.walk()
	for node in tokens {
		if node.kind != .token { continue }
		if node.token != .identifier { continue }
		expected := bindings.definition_at(node.start)
		assert snapshot.definition(id, node.start) == expected, node.text()
	}
}

fn test_closed_sources_release_shared_syntax_and_disk_queries_stay_bounded() {
	mut store := Store.new()
	uri := 'file:///syntax-lifetime.v'
	content := 'fn value(n int) int { return n }'
	id := store.set_disk(uri, content)!
	mut registry := Registry.new(id)
	disk := project_source(store.view(id)!, mut registry)
	assert disk.syntax == none
	store.open(uri, 1, content)!
	assert disk.reuse(store.view(id)!) == none
	opened := project_source(store.view(id)!, mut registry)
	assert opened.syntax != none
	active := [Module[Source]{'app', [opened]}]
	before := Project.new(opened.view.revision, active)!
	assert before.definition(id, content.last_index('n }')?) != none
	store.close(uri)!
	closed := project_source(store.view(id)!, mut registry)
	assert closed.syntax == none
	assert opened.syntax != none
	modules := [Module[Source]{'app', [closed]}]
	snapshot := before.revise(closed.view.revision, modules)!
	assert snapshot.bound == none
	assert snapshot.definition(id, content.last_index('n }')?) != none
	assert snapshot.source(id)?.syntax == none
	assert snapshot.bound?.source.syntax != none
}

fn test_unchanged_body_reuses_hir_but_rebinds_dependency_positions() {
	mut store := Store.new()
	library := 'pub struct Row {}'
	content := 'import lib\nfn read(value lib.Row) lib.Row { return value }'
	lib := store.set_disk('file:///rows.v', library)!
	app := store.open('untitled:reader', 1, content)!
	mut lib_registry := Registry.new(lib)
	mut app_registry := Registry.new(app)
	dependency := project_source(store.view(lib)!, mut lib_registry)
	client := project_source(store.view(app)!, mut app_registry)
	app_module := Module[Source]{'app', [client]}
	lib_module := Module[Source]{'lib', [dependency]}
	inputs := [app_module, lib_module]
	before := Project.new(client.view.revision, inputs)!
	point := content.index('Row')?
	old := before.definition(app, point)?
	body := before.bound?.semantics.bodies[0].body
	store.set_disk('file:///rows.v', '// shifted\n' + library)!
	updated := project_source(store.view(lib)!, mut lib_registry)
	reused := client.reuse(store.view(app)!)?
	current_app := Module[Source]{'app', [reused]}
	current_lib := Module[Source]{'lib', [updated]}
	changed := [current_app, current_lib]
	after := before.revise(reused.view.revision, changed)!
	current := after.definition(app, point)?
	assert voidptr(after.bound?.semantics.bodies[0].body) == voidptr(body)
	assert current.target.selection.start == old.target.selection.start + 11
	assert before.definition(app, point)? == old
	isolated := before.revise(client.view.revision, [inputs[0]])!
	assert isolated.definition(app, point) == none
}

fn test_whole_file_queries_relocate_facts_and_binding_targets() {
	mut store := Store.new()
	uri := 'untitled:whole-file'
	content := 'struct Row {}\nfn first(x Row) Row { return x }\n' +
		'fn second(y Row) Row { return y }'
	id := store.open(uri, 1, content)!
	mut registry := Registry.new(id)
	view := store.view(id)!
	parsed := File.new(view.text)!
	source := parsed.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	before := Project.new(view.revision, inputs)!
	before.highlights(id, parsed, Span{0, content.len})!
	old := before.bound?
	assert old.semantics.region() == none
	updated_text := '// moved\n' + content
	store.change(uri, 2, [Edit{ text: updated_text }], .utf16)!
	current := store.view(id)!
	updated_file := parsed.revise(current.text)!
	updated_source := updated_file.source(current, mut registry)!
	changed := [Module[Source]{'app', [updated_source]}]
	after := before.revise(current.revision, changed)!
	cold := Project.new(current.revision, changed)!
	range := Span{0, updated_text.len}
	actual := after.highlights(id, updated_file, range)!
	assert actual == cold.highlights(id, updated_file, range)!
	bound := after.bound?
	assert bound.semantics.region() == none
	assert bound.semantics.bodies.len == 2
	for slot, body in bound.semantics.bodies {
		previous := old.semantics.bodies[slot].body
		assert voidptr(body.body) == voidptr(previous)
	}
	relocated := old.SourceBindings.revise(after.world, bound.semantics)?
	assert relocated == bound.SourceBindings
	assert relocated == after.world.bind_source(bound.semantics)!
	point := updated_text.last_index('return y')? + 7
	assert after.definition(id, point)? == cold.definition(id, point)?
}

fn test_equal_body_facts_do_not_prove_uniform_source_relocation() {
	mut store := Store.new()
	uri := 'untitled:body-mapping'
	content := 'fn read() { value := 1\nuse(value) }'
	id := store.open(uri, 1, content)!
	mut registry := Registry.new(id)
	source := project_source(store.view(id)!, mut registry)
	inputs := [Module[Source]{'app', [source]}]
	before := Project.new(source.view.revision, inputs)!
	point := content.last_index('value')?
	old := before.definition(id, point)?
	previous := before.bound?
	modified := content.replace('use(value)', '// 中😀\nuse(value)')
	store.change(uri, 2, [Edit{ text: modified }], .utf16)!
	updated := project_source(store.view(id)!, mut registry)
	changed := [Module[Source]{'app', [updated]}]
	after := before.revise(updated.view.revision, changed)!
	current := after.definition(id, modified.last_index('value')?)?
	assert current.target == old.target
	assert current.source.start == modified.last_index('value')?
	bound := after.bound?
	left := previous.semantics.bodies[0].body
	right := bound.semantics.bodies[0].body
	assert *left == *right
	assert voidptr(left) != voidptr(right)
	assert bound.semantics.displacement(previous.semantics) == none
	assert before.definition(id, point)? == old
}

fn test_region_identity_survives_insertion_before_its_declaration() {
	mut store := Store.new()
	uri := 'untitled:region-slot'
	content := 'fn target(value int) int { return value }'
	id := store.open(uri, 1, content)!
	mut registry := Registry.new(id)
	source := project_source(store.view(id)!, mut registry)
	modules := [Module[Source]{'app', [source]}]
	before := Project.new(source.view.revision, modules)!
	point := content.last_index('value')?
	original := before.definition(id, point)?
	cached := before.bound?
	prefix := 'fn inserted() {}\n'
	store.change(uri, 2, [Edit{ text: prefix + content }], .utf16)!
	changed := project_source(store.view(id)!, mut registry)
	updated := [Module[Source]{'app', [changed]}]
	after := before.revise(changed.view.revision, updated)!
	cold := Project.new(changed.view.revision, updated)!
	expected := cold.definition(id, point + prefix.len)?
	assert after.definition(id, point + prefix.len)? == expected
	assert before.definition(id, point)? == original
	current := after.bound?
	region := Span{prefix.len, prefix.len + content.len}
	assert current.semantics.region()? == region
	previous_body := cached.semantics.bodies[0].body
	assert voidptr(current.semantics.bodies[0].body) == voidptr(previous_body)
	assert cached.semantics.region()? == Span{0, content.len}
}
