module analysis

import modules.testkit.tokens
import modules.testkit.semantic
import modules.vfs { FileId, Store }
import modules.project { Module, SourceSelection }
import modules.parser { EntryPoint }
import modules.text { EditBuffer, Edit, Snapshot }
import modules.hir { Registry, Span }
import modules.task { Cancellation, Control }

fn test_source_regions_preserve_complete_and_partial_parse_boundaries() {
	content := 'fn first() { println(1) }\nfn second() { println(2) }'
	mut store := &Store{}
	id := store.open('untitled:regions', 1, content)!
	view := store.view(id)!
	mut full_files := Files.new(store)
	full_files.parse(view, .file)!
	full := full_files.source(view)!
	mut outline_files := Files.new(store)
	outline := outline_files.source(view)!
	whole := Span{0, content.len}
	root := full.region(whole)!.tree.root()
	assert root.same_syntax(full.queries.syntax.tree.root())
	offset := content.index('println(1)')?
	first := Span{offset, offset}
	partial := outline.region(first)!
	assert partial.kind == .function_declaration
	assert partial.text() == 'fn first() { println(1) }\n'
	assert outline.queries.parsed() == none
	complete := outline.region(whole)!
	assert (complete.tree).root().same_syntax((full.queries.syntax.tree).root())
	expanded := outline.queries.parsed()?
	assert expanded.diagnostics == full.queries.syntax.diagnostics
	assert expanded.lexical == full.queries.syntax.lexical
	reused := outline.region(first)!.tree.root()
	assert reused.same_syntax(complete.tree.root())
	assert outline.queries.syntax.entry == .declarations
	declarations := outline.queries.syntax.tree.root()
	assert !declarations.same_syntax((complete.tree).root())
}

fn test_clean_file_has_no_diagnostics() {
	source := 'module main\nfn main() { println("中😀") }'
	snapshot := Snapshot.new(source)!
	file := semantic.file(.file, snapshot)!
	assert file.text == snapshot
	assert file.syntax.tree.root().text() == source
	assert file.syntax.diagnostics.len + file.syntax.lexical.len == 0
}

fn test_declaration_workspace_is_bounded_and_independent_of_published_files() {
	mut store := &Store{}
	first := store.open('untitled:first', 1, 'fn first() {}')!
	second := store.open('untitled:second', 1, 'fn second( {')!
	mut files := Files.new(store)
	before := files.parse(store.view(first)!, .declarations)!
	after := files.parse(store.view(second)!, .declarations)!
	assert files.parsing.capacity() > 0
	assert files.parsing.capacity() <= files.parsing.limit
	assert after.syntax.diagnostics.len > 0
	files.budget(0)
	assert files.parsing.capacity() == 0
	files.clear()
	assert before.syntax.tree.root().text() == 'fn first() {}'
	assert after.syntax.tree.root().text() == 'fn second( {'
	assert after.syntax.diagnostics.len > 0
}

fn test_import_query_normalizes_dependencies_without_semantic_lowering() {
	content := 'module old\nimport net.http as api\nimport os\nimport os\n' +
		'$if linux { import time }\nfn run() {}'
	mut store := &Store{}
	id := store.open('untitled:imports', 1, content)!
	mut files := Files.new(store)
	view := store.view(id)!
	before := files.imports(view)!
	assert before.paths.map(it.path) == ['net.http', 'os', 'time']
	memo := files.files[id] or { panic('missing file cache') }
	assert memo.value.queries == none
	assert voidptr(before) == voidptr(files.imports(view)!)
	files.parse(view, .declarations)!
	changed := 'module newer\nimport time\nimport os\nimport net.http\n'
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	after := files.imports(store.view(id)!)!
	assert after.paths.map(it.path) == before.paths.map(it.path)
	assert before.paths.last().guard != ''
	assert after.paths.last().guard == ''
	assert files.summary(id, changed)?.module_name == 'newer'
	assert files.summary(id, content)?.module_name == 'old'
}

fn test_import_tree_reuses_headers_and_reads_conditional_imports() {
	header := 'module main\nimport net.http\n'
	body := 'fn main() { println(42) }\n'
	mut store := &Store{}
	id := store.open('untitled:header', 1, header + body)!
	mut files := Files.new(store)
	view := store.view(id)!
	tree := files.import_tree(view)!
	assert tree.source == header
	assert voidptr(tree) == voidptr(files.import_tree(view)!)
	full := files.parse(view, .declarations)!
	assert voidptr(full.syntax.tree) == voidptr(files.import_tree(view)!)
	conditional := '$if linux { import os }'
	content := header + body + conditional
	store.change(view.uri, 2, [Edit{ text: content }], .utf16)!
	changed := store.view(id)!
	assert files.import_tree(changed)!.source == content
	assert files.imports(changed)!.paths.map(it.path) == ['net.http', 'os']
}

fn test_old_analysis_survives_text_replacement() {
	snapshot := Snapshot.new('fn main() {')!
	before := semantic.file(.file, snapshot)!
	issues := before.syntax.diagnostics
	edits := [Edit{ text: 'fn main() {}' }]
	mut buffer := EditBuffer(snapshot).apply(edits, .utf16)!
	updated := buffer.snapshot()
	after := semantic.file(.file, updated)!
	assert after.syntax.diagnostics.len == 0
	assert before.syntax.diagnostics == issues
	assert before.syntax.tree.root().text() == 'fn main() {'
}

fn test_query_projections_stop_body_changes_and_update_positions() {
	mut store := &Store{}
	content := 'import dep\nfn f(value int) int { return value }'
	id := store.open('untitled:queries', 1, content)!
	mut files := Files.new(store)
	before := store.view(id)!
	imports := files.imports(before)!
	original := files.source(before)!
	body := content.replace('return value', 'x := value\nreturn x')
	changed := '// 中😀\n' + body
	store.change(before.uri, 2, [Edit{ text: changed }], .utf16)!
	after := store.view(id)!
	assert files.imports(after)! == imports
	assert files.imports_unchanged(original, store.view(id)!)!
	assert original.view.text.content == content
	current := files.source(after)!
	assert current.index().same_declarations(original.index())
	assert current.index().surface.origins != original.index().surface.origins
	dependency := Edit{ text: changed.replace('dep', 'other') }
	store.change(before.uri, 3, [dependency], .utf16)!
	assert !files.imports_unchanged(original, store.view(id)!)!
}

fn test_snapshot_refresh_observes_changes_and_rejects_released_inputs() {
	mut store := &Store{}
	id := store.open('untitled:observed', 1, 'import lib\nfn f() {}')!
	other := store.open('untitled:unrelated', 1, 'fn other() {}')!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	before := store.view(id)!
	snapshot := projects.project(before)!
	entry := projects.projects[id] or { panic('missing project') }
	mut query := entry.value.query
	updated := Edit{ text: 'fn changed() {}' }
	store.change(store.uri(other)!, 2, [updated], .utf16)!
	assert voidptr(query.refresh(mut files)!) == voidptr(snapshot)
	store.change(before.uri, 2, [Edit{ text: 'import changed' }], .utf16)!
	current := query.refresh(mut files)!
	assert current.source(id)?.view.text.content == 'import changed'
	assert snapshot.source(id)?.view.text.content == before.text.content
	store.close(before.uri)!
	store.close(store.uri(other)!)!
	store.reset()
	if _ := query.refresh(mut files) {
		assert false
	}
}

fn test_cache_budget_releases_closed_inputs_without_invalidating_results() {
	mut store := &Store{}
	active := store.open('untitled:active', 1, 'fn active() {}')!
	cold := store.set_disk('file:///cold.v', 'struct Cold {}')!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	files.budget(1)
	projects.project(store.view(active)!)!
	before := files.parse(store.view(cold)!, .declarations)!
	rows := files.symbols(store.view(cold)!, .full)!.items
	assert files.trim() == ['file:///cold.v']
	assert files.cached(cold) == none
	assert files.cached(active) != none
	assert rows[0].name == 'Cold'
	assert before.syntax.tree.root().text() == 'struct Cold {}'
	store.close('untitled:active')!
	projects.retain_open()
	assert files.len() == 0
	assert files.recency.cost == 0
}

fn test_budget_evicts_prepared_bodies_before_binding() {
	mut store := &Store{}
	content := 'fn f(seed int) { value := seed\nuse(value) }'
	id := store.open('untitled:prepared-budget', 1, content)!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	snapshot := projects.project(store.view(id)!)!
	point := content.last_index('value')?
	source := snapshot.source(id)?
	expected := source.local(point, none)?.link
	point_id := source.query_id(Span{point, point})!
	query := source.queries.cached(point_id)?
	assert query.value.prepared != none
	assert query.value.bound == none
	files.budget(0)
	assert projects.trim().len == 0
	assert source.queries.slots.len == 0
	assert source.local(point, none)?.link == expected
	assert query.value.prepared != none
}

fn test_body_budget_does_not_charge_shared_file_storage() {
	unused := 'fn unused() {\n' + 'value := 0\n'.repeat(10000) + '}\n'
	content := unused + 'fn f(seed int) { value := seed\nuse(value) }'
	for entry in [EntryPoint.file, .declarations] {
		mut store := &Store{}
		id := store.open('untitled:shared-storage', 1, content)!
		mut files := Files.new(store)
		mut projects := Projects.new(files)
		view := store.view(id)!
		files.parse(view, entry)!
		snapshot := projects.project(view)!
		point := content.last_index('value')?
		source := snapshot.source(id)?
		expected := source.local(point, none)?.link
		region := Span{point, point}
		key := source.query_id(region)!
		before := source.queries.cached(key)?.value.prepared?
		files.budget(64 * 1024)
		assert projects.trim().len == 0
		assert source.local(point, none)?.link == expected
		after := source.queries.cached(key)?.value.prepared?
		assert voidptr(before) == voidptr(after)
	}
}

fn test_empty_body_queries_still_consume_cache_budget() {
	mut store := &Store{}
	id := store.open('untitled:empty-body-budget', 1, 'fn empty() {}')!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	view := store.view(id)!
	files.parse(view, .file)!
	snapshot := projects.project(view)!
	source := snapshot.source(id)?
	assert source.local(3, none) == none
	assert source.queries.slots.len == 1
	point := source.view.text.content.index_u8(`{`)
	assert source.local(point, none) == none
	assert source.queries.slots.len == 2
	point_id := source.query_id(Span{point, point})!
	assert source.queries.cached(point_id)?.value.prepared != none
	assert source.queries.parsed() != none
	files.budget(0)
	projects.trim()
	assert source.queries.slots.len == 0
}

fn test_body_budget_evicts_old_regions_without_discarding_hot_regions() {
	content := 'fn first(seed int) { use(seed) }\n' +
		'fn second(seed int) { use(seed) }'
	mut store := &Store{}
	id := store.open('untitled:evict-regions', 1, content)!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	view := store.view(id)!
	snapshot := projects.project(view)!
	first := content.index('use(seed)')? + 4
	second := content.last_index('use(seed)')? + 4
	source := snapshot.source(id)?
	source.local(first, none)?
	source.local(second, none)?
	first_id := source.query_id(Span{first, first})!
	mut latest := source.queries.cached(first_id)?
	retained := latest.value.prepared?

	bytes := files.bodies.cost
	files.budget(bytes * 3 / 4)
	projects.trim()
	assert source.queries.slots.len == 1
	assert voidptr(source.queries.cached(first_id)?.value.prepared?) ==
		voidptr(retained)
	second_id := source.query_id(Span{second, second})!
	assert source.queries.cached(second_id) == none
}

fn test_body_accounting_rechecks_released_declaration_owners() {
	mut store := &Store{}
	content := 'import lib\nfn f(row lib.Row) { row.value }'
	app := store.open('untitled:owned-app', 1, content)!
	lib := store.open('untitled:owned-lib', 1,
		'pub struct Row { pub: value int }')!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	inputs := [Module[FileId]{'app', [app]}, Module[FileId]{'lib', [lib]}]
	projects.install(SourceSelection{}.membership([inputs]))
	before := projects.project(store.view(app)!)!
	point := content.last_index('value')?
	expected := before.definition(app, point)?
	source := before.source(app)?

	shared_cost := files.bodies.cost
	store.change('untitled:owned-lib', 2,
		[Edit{ text: 'pub struct Other {}' }], .utf16)!
	files.source(store.view(lib)!)!

	assert files.bodies.cost == shared_cost
	assert before.definition(app, point)? == expected
}

fn test_bulk_retirement_removes_every_unreachable_file_and_body() {
	mut store := &Store{}
	mut files := Files.new(store)
	mut content := ''
	for index in 0 .. 100 {
		uri := 'untitled:retired-${index}'
		id := store.set_disk(uri, 'fn f() {}')!
		files.source(store.view(id)!)!
		content += 'fn f${index}(seed int) { use(seed) }\n'
	}
	files.retain(map[FileId]bool{})
	assert files.len() == 0
	uri := 'untitled:many-bodies'
	id := store.open(uri, 1, content)!
	mut projects := Projects.new(files)
	before := projects.project(store.view(id)!)!
	source := before.source(id)?
	for slot in 0 .. source.index().surface.items.len {
		origin := source.index().surface.origins[slot]
		source.local(origin.range.end - 3, none)
	}
	assert source.queries.slots.len == 100
	store.change(uri, 2, [Edit{ text: 'fn keep() {}' }], .utf16)!
	after := projects.project(store.view(id)!)!
	assert after.source(id)?.queries.slots.len == 0
}

fn test_body_budget_excludes_derived_module_lookup_tables() {
	declarations := []string{len: 2048, init: 'fn target${index}() {}'}
	content := declarations.join('\n') + '\nfn use() { target0() }'
	mut store := &Store{}
	id := store.open('untitled:module-read', 1, content)!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	snapshot := projects.project(store.view(id)!)!
	point := content.last_index('target0')?
	expected := snapshot.definition(id, point)?
	source := snapshot.source(id)?
	point_id := source.query_id(Span{point, point})!
	query := source.queries.cached(point_id)?
	before := query.value.bound?
	files.budget(320 * 1024)
	projects.trim()
	retained := source.queries.cached(point_id)?
	assert voidptr(retained.value.bound?.semantics) == voidptr(before.semantics)
	assert retained.value.bound?.names == before.names
	assert snapshot.definition(id, point)? == expected
}

fn test_cold_file_budget_preserves_recent_queries_that_fit() {
	mut store := &Store{}
	a := store.set_disk('file:///first.v', 'fn first() {}')!
	b := store.set_disk('file:///other.v', 'fn other() {}')!
	mut files := Files.new(store)
	first := store.view(a)!
	other := store.view(b)!
	expected := files.symbols(first, .full)!.items
	files.symbols(other, .full)!
	files.trim()
	assert files.symbols(first, .full)!.items.data == expected.data
	memo := files.files[a] or { panic('missing cached file') }
	files.budget(memo.value.cache_cost())
	assert files.trim() == [other.uri]
	assert files.cached(a) != none
	assert files.cached(b) == none
	assert files.symbols(first, .full)!.items.data == expected.data
}

fn test_cold_file_budget_reaccounts_previously_pinned_inputs() {
	mut store := &Store{}
	id := store.set_disk('file:///retained.v', 'fn retained() {}')!
	mut files := Files.new(store)
	view := store.view(id)!
	expected := files.symbols(view, .full)!.items
	files.trim()
	files.budget(0)
	files.pin({
		id: true
	})
	assert files.trim().len == 0
	assert files.symbols(view, .full)!.items.data == expected.data
	files.pin(map[FileId]bool{})
	assert files.trim() == [view.uri]
	assert files.cached(id) == none
	assert files.symbols(view, .full)!.items == expected
}

fn test_cold_file_order_survives_deferred_accounting_and_pinning() {
	mut store := &Store{}
	a := store.set_disk('file:///a.v', 'fn a() {}')!
	b := store.set_disk('file:///b.v', 'fn b() {}')!
	c := store.set_disk('file:///c.v', 'fn c() {}')!
	mut files := Files.new(store)
	for id in [a, b, c, a] { files.symbols(store.view(id)!, .full)! }
	files.pin({
		c: true
	})
	files.budget(0)
	expected := ['file:///b.v', 'file:///a.v']
	assert files.trim() == expected
	assert files.recency.oldest == none
	files.pin(map[FileId]bool{})
	assert files.trim() == ['file:///c.v']
	assert files.len() == 0
	files.symbols(store.view(a)!, .full)!
	assert files.trim() == ['file:///a.v']
}

fn test_budget_accounting_starts_when_a_reclaimable_query_is_published() {
	mut store := &Store{}
	content := 'fn f(value int) int { return value }'
	id := store.open('untitled:budget-demand', 1, content)!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	mut snapshot := projects.project(store.view(id)!)!
	projects.trim()
	memo := files.files[id] or { panic('missing input') }
	assert files.bodies.cost == 0 && files.recency.cost == 0
	point := content.last_index('value')?
	expected := snapshot.definition(id, point)?
	projects.trim()
	assert files.cached(id) != none
	assert files.bodies.cost > 0
	files.budget(0)
	projects.trim()
	assert files.bodies.oldest == none
	assert snapshot.definition(id, point)? == expected
}

fn test_whole_queries_replace_regions_and_preserve_old_snapshots() {
	mut store := &Store{}
	first := 'fn first(seed int) int { value := seed\nreturn value }'
	second := 'fn second(seed int) int { return seed }'
	content := first + '\n' + second
	id := store.open('untitled:aggregate', 1, content)!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	mut snapshot := projects.project(store.view(id)!)!
	point := first.last_index('value')?
	partial := snapshot.source(id)?.bind(Span{point, point}, snapshot.world)!
	part := partial.semantics.bodies[0]
	retained := part
	whole := snapshot.source(id)?.bind(Span{0, content.len}, snapshot.world)!
	complete := whole.semantics.bodies[0]
	assert voidptr(complete) != voidptr(retained)
	assert complete.locals == retained.locals
	assert complete.references == part.references
	assert complete.types == part.types
	source := snapshot.source(id)?
	key := source.query_id(Span{point, point})!
	mut owner := source.queries

	assert owner.cached(key) == none

	recovered := snapshot.source(id)?.bind(Span{point, point}, snapshot.world)!
	restored := recovered.semantics.bodies[0]
	assert voidptr(restored) == voidptr(complete)
	assert restored.locals.data == complete.locals.data
	assert restored.references.data == complete.references.data
	updated := content.replace('value', 'other')
	store.change('untitled:aggregate', 2, [Edit{ text: updated }], .utf16)!
	mut changed := projects.project(store.view(id)!)!
	current := changed.source(id)?.bind(Span{0, updated.len}, changed.world)!
	assert voidptr(current.semantics.bodies[0]) != voidptr(retained)
	assert current.semantics.bodies[0].locals[1].name == 'other'
	assert retained.locals[1].name == 'value'
	mut cold_files := Files.new(store)
	mut cold_projects := Projects.new(cold_files)
	mut cold := cold_projects.project(store.view(id)!)!
	range := Span{0, updated.len}
	expected := tokens.highlights(cold, id, range)!
	assert tokens.highlights(changed, id, range)! == expected
}

fn test_full_queries_adopt_only_bodies_from_the_current_complete_parse() {
	content := 'fn first() { use(1) }\nfn second() { use(2) }'
	mut store := &Store{}
	id := store.open('untitled:reuse', 1, content)!
	view := store.view(id)!
	mut files := Files.new(store)
	source := files.source(view)!
	files.parse(view, .file)!
	first := content.index('use(1)')?
	second := content.index('use(2)')?
	old := source.prepare(Span{first, first})!.region
	mut owner := source.queries
	owner.remove(0)
	replacement := EntryPoint.file.source(content)!
	owner.input(replacement)
	current := source.prepare(Span{second, second})!.region
	whole := Span{0, content.len}
	mut token := &Cancellation{}
	token.cancel()
	if _ := source.prepare(whole, Control{ token: token }) {
		assert false
	}
	assert owner.cached(current.id)?.value.prepared != none
	assert owner.cached(0)?.value.prepared == none
	all := source.prepare(whole)!.region
	assert all.bodies.len == 2
	assert voidptr(all.bodies[0]) != voidptr(old.bodies[0])
	assert voidptr(all.bodies[1]) == voidptr(current.bodies[0])
	assert owner.slots.len == 1
	assert all.bodies[0].references == old.bodies[0].references
}

fn test_parse_upgrades_share_one_query_owner_until_close() {
	mut store := &Store{}
	content := 'fn f(seed int) int { value := seed\nreturn value }'
	uri := 'untitled:parse-upgrade'
	id := store.open(uri, 1, content)!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	view := store.view(id)!
	snapshot := projects.project(view)!
	point := content.last_index('value')?
	expected := snapshot.definition(id, point)?

	owner := files.files[id] or { panic('missing owner') }
	declarations := owner.value.queries?
	assert declarations.cache != none
	full := files.parse(view, .file)!

	assert voidptr(files.source(view)!.queries) == voidptr(declarations)
	assert files.bodies.cost > 0
	store.close(uri)!
	projects.retain_open()
	assert files.bodies.oldest == none
	assert files.bodies.cost == 0
	assert files.len() == 0
	assert declarations.cache == none
	assert full.syntax.tree.source == content
	assert snapshot.definition(id, point)? == expected
}

fn test_body_collection_growth_and_removal_preserve_accounting() {
	body := '() { value := 1\nuse(value) }'
	forms := []string{len: 96, init: 'fn f${index}${body}'}
	content := forms.join('\n')
	mut store := &Store{}
	id := store.open('untitled:collection-growth', 1, content)!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	mut snapshot := projects.project(store.view(id)!)!
	source := snapshot.source(id)?
	mut queries := source.queries
	mut start := 0
	mut points := []int{cap: forms.len}
	for form in forms {
		point := start + form.last_index('value')?
		link := snapshot.definition(id, point)?
		assert link.target.selection.start == start + form.index('value')?

		points << point
		start += form.len + 1
	}
	for point in points {
		before := snapshot.definition(id, point)?
		key := source.query_id(Span{point, point})!
		queries.remove(key)
		assert snapshot.definition(id, point)? == before
	}
	files.clear()
	assert files.bodies.cost == 0
}

fn test_syntax_queries_create_semantic_owners_only_when_needed() {
	mut store := &Store{}
	id := store.open('untitled:lazy-owner', 1, 'fn first() {}')!
	mut files := Files.new(store)
	view := store.view(id)!
	assert files.symbols(view, .full)!.items[0].name == 'first'
	declarations := files.cached(id)?
	memo := files.files[id] or { panic('missing file cache') }
	assert memo.value.queries == none
	assert files.bodies.oldest == none
	full := files.parse(view, .file)!
	assert memo.value.queries == none
	assert files.bodies.oldest == none
	source := files.source(view)!
	assert memo.value.queries != none
	assert voidptr(files.source(view)!.queries) == voidptr(source.queries)
	assert source.queries.cache != none
}

fn test_completed_syntax_queries_match_their_input_content() {
	content := 'fn first() {}'
	parsed := EntryPoint.file.source(content)!
	mut registry := Registry{ file: FileId(1) }
	revision := registry.capture(parsed.tree)
	mut queries := Regions{ revision: revision, syntax: parsed }
	queries.input(parsed)
	copy := content.clone()
	assert voidptr(queries.parsed()?) == voidptr(parsed)
	outlined := EntryPoint.declarations.source(copy)!
	queries.input(outlined)
	assert voidptr(queries.parsed()?) == voidptr(parsed)
	assert queries.parsed()?.tree.source == content
}

fn test_shared_parse_inputs_are_charged_and_evicted_without_lowering() {
	mut store := &Store{}
	content := 'fn first(value int) int { return value }'
	id := store.open('untitled:parse-budget', 1, content)!
	view := store.view(id)!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	snapshot := projects.project(view)!
	source := snapshot.source(id)?
	file := files.parse(view, .file)!
	query := source.queries.cached(0)?
	assert voidptr(source.queries.parsed()?) == voidptr(file.syntax)
	assert query.value.prepared == none

	assert files.bodies.cost > 0
	files.budget(0)
	assert files.trim().len == 0
	assert source.queries.slots.len == 0
	assert files.bodies.cost == 0
	assert file.syntax.tree.source == content
	whole := Span{0, content.len}
	tree := source.region(whole)!.tree
	assert voidptr(tree) == voidptr(file.syntax.tree)
	assert source.local(content.last_index('value')?, none) != none
}

fn test_shared_parse_reads_keep_the_used_root_query_recent() {
	mut store := &Store{}
	first_text := 'fn first(value int) int { return value }'
	second_text := first_text.replace('first', 'other')
	first_id := store.open('untitled:parse-first', 1, first_text)!
	second_id := store.open('untitled:parse-second', 1, second_text)!
	mut files := Files.new(store)
	first := files.source(store.view(first_id)!)!
	files.parse(store.view(first_id)!, .file)!
	second := files.source(store.view(second_id)!)!
	files.parse(store.view(second_id)!, .file)!
	retained := first.queries.parsed()?

	bytes := files.bodies.cost
	files.budget(bytes * 3 / 4)
	files.trim()
	assert voidptr(first.queries.parsed()?) == voidptr(retained)
	assert second.queries.parsed() == none
}

fn test_retention_changes_transfer_file_cost_without_double_charging() {
	mut store := &Store{}
	uri := 'file:///retained.v'
	id := store.set_disk(uri, 'fn retained() {}')!
	mut files := Files.new(store)
	before := files.source(store.view(id)!)!

	bytes := files.recency.cost
	assert bytes > 0
	files.pin({
		id: true
	})

	assert files.recency.cost == 0
	files.pin(map[FileId]bool{})

	assert files.recency.cost == bytes
	files.pin({
		id: true
	})
	store.set_disk(uri, 'fn changed() {}')!
	after := files.source(store.view(id)!)!
	files.pin(map[FileId]bool{})

	assert before.view.text.content == 'fn retained() {}'
	assert after.view.text.content == 'fn changed() {}'
	entry := files.files[id] or { panic('missing changed file') }
	assert files.recency.cost == entry.value.cache_cost()
}

fn test_delimiter_fixes_verify_selection_and_document_on_each_snapshot() {
	mut store := &Store{}
	mut files := Files.new(store)
	uri := 'untitled:repair'
	source := 'fn one() { call(1 }\nfn two() { §'
	id := store.open(uri, 1, source)!
	view := store.view(id)!
	fixes := files.delimiter_fix(view, Span{0, source.len})!
	assert fixes.map(it.text) == [')', '}']
	assert fixes[1].start == source.len

	updated := source + ' //'
	store.change(uri, 2, [Edit{ text: updated }], .utf16)!
	current := store.view(id)!
	file := Span{0, updated.len}
	assert files.delimiter_fix(current, file)!.len == 0
	at := source.index('1 }')? + 2
	local := files.delimiter_fix(current, Span{at, at})!
	assert local.map(it.text) == [')']
	assert local[0].start == at - 1
	assert files.delimiter_fix(current, file)!.len == 0
}
