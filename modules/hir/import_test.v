module hir

import modules.ast { BuildImport }
import modules.parser { EntryPoint }
import modules.vfs { FileId }

fn import_surface(source string) Surface {
	parsed := EntryPoint.file.source(source) or { panic(err) }
	return Surface.lower(parsed.tree)
}

fn test_imports_lower_paths_aliases_and_selected_names_without_trivia() {
	source := 'import net. /* 中 */ http as web { Request, @type }\n' +
		'import os\nimport io as _\nimport foo as @match'
	surface := import_surface(source)
	assert surface.imports.len == 4
	path := BuildImport{ path: 'net.http' }
	expected := Import{path, 'web', ['Request', 'type'], true}
	assert *surface.imports[0] == expected
	assert *surface.imports[1] == Import{ path: 'os', alias: 'os' }
	assert surface.imports[2].alias == '_'
	assert surface.imports[3].alias == 'match'
	assert surface.items.all(it.kind == .import_declaration)
	assert surface.origins[0].range.end <= source.len
}

fn test_incomplete_imports_do_not_invent_a_path_or_alias() {
	sources := ['import', 'import net.', 'import os as', 'import net..http']
	for source in sources {
		assert import_surface(source).imports.len == 0, source
	}
	partial := import_surface('import os { read_file,')
	assert partial.imports[0].symbols == ['read_file']
	assert !partial.imports[0].complete
}

fn test_modifiers_distinguish_public_methods_and_conditional_attributes() {
	source := 'fn private() {}\npub fn public() {}\n' +
		'@[if debug]\nfn gated() {}\nfn (x Item) method() {}'
	surface := import_surface(source)
	assert surface.items[0].modifiers == Modifiers.zero()
	assert surface.items[1].modifiers.has(.exported)
	assert surface.items[2].modifiers.has(.conditional)
	assert surface.items[3].modifiers.has(.method)
	assert !surface.items[0].modifiers.has(.method)
	broken := import_surface('fn (mut) method() {}')
	assert broken.items[0].modifiers.has(.method)
}

fn test_definition_ids_map_each_name_and_reject_missing_or_foreign_names() {
	mut registry := Registry{ file: FileId(4) }
	parsed := EntryPoint.file.source('struct S { x, y int }')!
	index := registry.revise(parsed.tree)
	id := index.id(1)
	first := SymbolId{.declaration, 0, id}
	second := SymbolId{.declaration, 1, id}
	assert index.definition(first)?.selection.start == 11
	assert index.definition(second)?.selection.start == 14
	assert index.definition(SymbolId{.declaration, 2, id}) == none
	mut other := Registry{ file: FileId(5) }
	other_parse := EntryPoint.file.source('struct S { x int }')!
	foreign := other.revise(other_parse.tree)
	assert foreign.definition(first) == none
}

fn test_keyword_module_paths_and_escaped_module_rejection() {
	surface := import_surface('import type\nimport pkg.type\nimport type.bar')
	assert surface.imports[0].path == 'type'
	assert surface.imports[1].alias == 'type'
	assert surface.imports[2].path == 'type.bar'
	assert import_surface('import @foo').imports.len == 0
	assert import_surface('import pkg.@type').imports.len == 0
}

fn test_invalid_selected_tokens_keep_the_import_incomplete() {
	sources := [
		'import os { ?read_file }',
		'import os { "bad" }',
		'import os { read_file. }',
		'import os { read_file,, }',
	]
	for source in sources {
		assert !import_surface(source).imports[0].complete
	}
}
