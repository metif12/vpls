module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.text { Edit }
import modules.vfs { Store }
import rand

fn Campaign.project_revisions() ! {
	mut store := Store.new()
	uri := 'untitled:revision'
	content := 'struct Item {}\nfn read(value Item) Item { return value }'
	id := store.open(uri, 1, content)!
	mut registry := Registry.new(id)
	view := store.view(id)!
	source := File.new(view.text)!.source(view, mut registry)!
	mut inputs := [Module[Source]{'app', [source]}]
	mut previous := Project.new(view.revision, inputs)!
	forms := [
		content,
		content.replace('return value', 'copy := value\nreturn copy'),
		content.replace('Item', 'Other'),
		'import absent\n' + content,
		content.replace('value Item', 'value &Item'),
	]
	for version in 2 .. 6 {
		form := forms[rand.intn(forms.len)!]
		content_now := '// revision\n'.repeat(rand.intn(4)!) + form
		store.change(uri, version, [Edit{ text: content_now }], .utf16)!
		current := store.view(id)!
		parsed := File.new(current.text)!
		updated := parsed.source(current, mut registry)!
		inputs = [Module[Source]{'app', [updated]}]
		revised := previous.revise(current.revision, inputs)!
		cold := Project.new(current.revision, inputs)!
		point := content_now.last_index('value') or { panic('missing query') }
		assert revised.definition(id, point) == cold.definition(id, point)
		expected_type := cold.type_definition(id, point)
		assert revised.type_definition(id, point) == expected_type
		expected_refs := cold.references(id, point, true)
		assert revised.references(id, point, true) == expected_refs
		hover := revised.hover(id, point) or { panic('missing hover') }
		expected := cold.hover(id, point) or { panic('missing cold hover') }
		assert hover.signature() == expected.signature()
		previous = revised
	}
}
