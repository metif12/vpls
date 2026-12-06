module main

import modules.testkit.semantic { ProjectEditor }
import modules.text { Encoding }

fn test_select_declaration_assignment_edits_preserve_old_project_targets() {
	content := 'fn f(value int, ch chan int) { select {\n' +
		'value := <-ch { asm amd64 { ; =r (value)\n} } } }'
	mut editor, old := ProjectEditor.open(content, none)!
	id := editor.app
	point := content.index('value)')?
	link := old.definition(id, point)?
	assert link.target.selection.start == content.index('value :=')?
	changed := '// 中😀\n' + content.replace(':=', '=')
	current := editor.replace(id, changed)!
	after := current.source(id)?
	query := changed.index('value)')?
	updated := current.definition(id, query)?
	assert updated.target.selection.start == changed.index('value int')?
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		range := after.range(updated.source, encoding)!
		assert after.view.text.offset(range.start, encoding)! == query
	}
	assert old.definition(id, point)? == link
	editor.close()!
	assert old.definition(id, point)? == link
}

fn test_lock_and_asm_operands_rebind_when_dependency_visibility_changes() {
	library := 'pub fn make() int { return 1 }'
	content := 'import lib as api\nfn f(state int) {\n' +
		'lock state { asm amd64 { ; =r (state)\n' +
		'; r (api.make())\n} } }'
	mut editor, before := ProjectEditor.open(content, library)!
	app := editor.app
	lib := editor.library()!
	point := content.index('make')?
	link := before.definition(app, point)?
	assert link.target.symbol.owner.file == lib
	after := editor.replace(lib, library.replace('pub ', ''))!
	assert after.definition(app, point) == none
	assert before.definition(app, point)? == link
	assert after.definition(app, content.index('state)')?) != none
}

fn test_assembly_selector_edits_do_not_turn_aliases_into_v_bindings() {
	content := 'fn f(value int) { asm amd64 { nop\n' +
		'; =r (value) as alias\n; ; value\n}\nafter(alias) }'
	mut editor, old := ProjectEditor.open(content, none)!
	id := editor.app
	point := content.index('value)')?
	link := old.definition(id, point)?
	assert old.definition(id, content.index('alias\n')?) == none
	assert old.definition(id, content.index('alias)')?) == none
	changed := content.replace('=r (value)', '=r value')
	current := editor.replace(id, changed)!
	assert current.definition(id, changed.index('value as')?) == none
	assert old.definition(id, point)? == link
}
