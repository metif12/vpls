module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.text { Edit, Encoding }
import modules.vfs { Store }

fn test_select_declaration_assignment_edits_preserve_old_project_targets() {
	mut store := Store.new()
	content := 'fn f(value int, ch chan int) { select {\n' +
		'value := <-ch { asm amd64 { ; =r (value)\n} } } }'
	id := store.open('untitled:select', 1, content)!
	mut registry := Registry.new(id)
	mut view := store.view(id)!
	before := File.new(view.text)!.source(view, mut registry)!
	inputs := [Module[Source]{'app', [before]}]
	old := Project.new(before.view.revision, inputs)!
	point := content.index('value)')?
	link := old.definition(id, point)?
	assert link.target.selection.start == content.index('value :=')?
	changed := '// 中😀\n' + content.replace(':=', '=')
	store.change(before.view.uri, 2, [Edit{ text: changed }], .utf16)!
	view = store.view(id)!
	after := File.new(view.text)!.source(view, mut registry)!
	modules := [Module[Source]{'app', [after]}]
	current := Project.new(after.view.revision, modules)!
	query := changed.index('value)')?
	updated := current.definition(id, query)?
	assert updated.target.selection.start == changed.index('value int')?
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		range := after.range(updated.source, encoding)!
		assert after.view.text.offset(range.start, encoding)! == query
	}
	assert old.definition(id, point)? == link
	store.close(before.view.uri)!
	assert old.definition(id, point)? == link
}

fn test_lock_and_asm_operands_rebind_when_dependency_visibility_changes() {
	mut store := Store.new()
	library := 'pub fn make() int { return 1 }'
	lib := store.set_disk('file:///concurrency-lib.v', library)!
	content := 'import lib as api\nfn f(state int) {\n' +
		'lock state { asm amd64 { ; =r (state)\n' +
		'; r (api.make())\n} } }'
	app := store.open('untitled:concurrency', 1, content)!
	mut ar := Registry.new(app)
	mut lr := Registry.new(lib)
	app_view := store.view(app)!
	lib_view := store.view(lib)!
	client := File.new(app_view.text)!.source(app_view, mut ar)!
	dependency := File.new(lib_view.text)!.source(lib_view, mut lr)!
	inputs := [
		Module[Source]{'app', [client]},
		Module[Source]{'lib', [dependency]},
	]
	before := Project.new(client.view.revision, inputs)!
	point := content.index('make')?
	link := before.definition(app, point)?
	assert link.target.symbol.owner.file == lib
	store.set_disk(dependency.view.uri, library.replace('pub ', ''))!
	updated := store.view(lib)!
	hidden := File.new(updated.text)!.source(updated, mut lr)!
	reused := client.reuse(store.view(app)!)?
	modules := [
		Module[Source]{'app', [reused]},
		Module[Source]{'lib', [hidden]},
	]
	after := Project.new(reused.view.revision, modules)!
	assert after.definition(app, point) == none
	assert before.definition(app, point)? == link
	assert after.definition(app, content.index('state)')?) != none
}

fn test_assembly_selector_edits_do_not_turn_aliases_into_v_bindings() {
	mut store := Store.new()
	content := 'fn f(value int) { asm amd64 { nop\n' +
		'; =r (value) as alias\n; ; value\n}\nafter(alias) }'
	id := store.open('untitled:asm', 1, content)!
	mut registry := Registry.new(id)
	mut view := store.view(id)!
	before := File.new(view.text)!.source(view, mut registry)!
	inputs := [Module[Source]{'app', [before]}]
	old := Project.new(before.view.revision, inputs)!
	point := content.index('value)')?
	link := old.definition(id, point)?
	assert old.definition(id, content.index('alias\n')?) == none
	assert old.definition(id, content.index('alias)')?) == none
	changed := content.replace('=r (value)', '=r value')
	store.change(before.view.uri, 2, [Edit{ text: changed }], .utf16)!
	view = store.view(id)!
	after := File.new(view.text)!.source(view, mut registry)!
	modules := [Module[Source]{'app', [after]}]
	current := Project.new(after.view.revision, modules)!
	assert current.definition(id, changed.index('value as')?) == none
	assert old.definition(id, point)? == link
}
