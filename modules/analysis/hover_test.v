module analysis

import modules.hir { Registry }
import modules.project { Module }
import modules.vfs { FileId, Store }

fn test_hover_projects_declarations_without_members_or_function_bodies() {
	content := '// Identity.\n@[inline]\n' +
		'pub fn identity[T](x T) T { return x }\n' +
		'// Box docs.\npub struct Box[T] {\n// Payload.\nvalue T\n}\n' +
		'type Alias = Box[int]\nconst size = 3\n' +
		'enum Color { red }\ninterface Reader { read() int }\n' +
		'fn (x Box[T]) get[T]() T { return x.value }\n'
	project, file := hover_project(content)
	expected := {
		'identity[T]': 'pub fn identity[T](x T) T'
		'Box[T] {':    'pub struct Box[T]'
		'value T':     'value T'
		'Alias =':     'type Alias = Box[int]'
		'size =':      'const size = 3'
		'Color {':     'enum Color'
		'red }':       'red'
		'Reader {':    'interface Reader'
		'read()':      'read() int'
		'get[T]':      'fn (x Box[T]) get[T]() T'
	}
	for query, signature in expected {
		hover := project.hover(file, content.index(query)?)?
		assert hover.signature() == signature, query
	}
	docs := {
		'identity[T]': 'Identity.'
		'Box[T] {':    'Box docs.'
		'value T':     'Payload.'
	}
	for query, documentation in docs {
		hover := project.hover(file, content.index(query)?)?
		assert hover.documentation() == documentation, query
	}
	assert project.hover(file, -1) == none
	assert project.hover(file, content.len) == none
	assert project.hover(FileId(999), 0) == none
}

fn test_hover_locals_generics_shadowing_and_captures_use_resolved_identity() {
	content := 'fn f[T](mut x T) T {\n' +
		'local := x\n{ x := 1\nuse(x) }\n' +
		'cb := fn [x] [U](y U) { use(x)\nuse(y)\ny as U }\n' +
		'other := fn () { use(x) }\nreturn local as T }'
	project, file := hover_project(content)
	expected := {
		'T](mut':     'type parameter T'
		'T }':        'type parameter T'
		'x T':        'parameter mut x T'
		'x\n{':       'parameter mut x T'
		'x) }\ncb':   'variable x'
		'x] [U]':     'parameter mut x T'
		'x)\nuse(y)': 'parameter mut x T'
		'y)\ny as':   'parameter y U'
		'U }':        'type parameter U'
		'local as':   'variable local'
	}
	for query, signature in expected {
		hover := project.hover(file, content.index(query)?)?
		assert hover.signature() == signature, query
		assert hover.documentation() == ''
	}
	assert project.hover(file, content.index('x) }\nreturn')?) == none
}

fn test_hover_documentation_obeys_trivia_boundaries_and_preserves_markdown() {
	content := '// Detached.\n\nfn detached() {}\n' +
		'fn preceding() {} // Trailing.\nfn trailing() {}\n' +
		'/* Block\n// Not a line comment. */\nfn block() {}\n' +
		'// First.\r\n//\r\n//     code\r\n// 中😀 **bold**\r\n' +
		'fn documented() {}\n'
	project, file := hover_project(content)
	for query in ['detached()', 'trailing()', 'block()'] {
		assert project.hover(file, content.index(query)?)?.documentation() == ''
	}
	hover := project.hover(file, content.index('documented()')?)?
	assert hover.documentation() == 'First.\n\n    code\n中😀 **bold**'

	endings := {
		'//':                 ''
		'// ':                ''
		'//  ':               ' '
		'//text\n//':         'text\n'
		'//text\r\n\t//':     'text\n'
		'//\n  //\n\t// end': '\n\nend'
	}
	for comments, expected in endings {
		source := comments + '\nfn target() {}'
		snapshot, id := hover_project(source)
		last := snapshot.hover(id, source.index('target')?)?
		assert last.documentation() == expected, comments
	}
}

fn test_hover_uses_frozen_dependency_documentation_and_signature() {
	mut store := Store.new()
	lib := store.set_disk('file:///hover-lib.v',
		'// Old.\npub fn read() int { return 1 }')!
	content := 'import lib as api\nfn f() { api.read() }'
	app := store.open('untitled:hover', 1, content)!
	mut lr := Registry.new(lib)
	mut ar := Registry.new(app)
	dependency := store.view(lib)!
	library := File.new(dependency.text)!.source(dependency, mut lr)!
	client := File.new(store.view(app)!.text)!.source(store.view(app)!, mut ar)!
	app_module := Module[Source]{'app', [client]}
	lib_module := Module[Source]{'lib', [library]}
	inputs := [app_module, lib_module]
	before := Project.new(client.view.revision, inputs)!
	offset := content.index('read()')?
	old := before.hover(app, offset)?
	store.set_disk('file:///hover-lib.v',
		'// New.\npub fn read() string { return "new" }')!
	changed := store.view(lib)!
	updated := File.new(changed.text)!.source(changed, mut lr)!
	reused := client.reuse(store.view(app)!)?
	updated_app := Module[Source]{'app', [reused]}
	updated_lib := Module[Source]{'lib', [updated]}
	current := [updated_app, updated_lib]
	after := Project.new(reused.view.revision, current)!
	assert after.hover(app, offset)?.signature() == 'pub fn read() string'
	assert after.hover(app, offset)?.documentation() == 'New.'
	assert old.signature() == 'pub fn read() int'
	assert old.documentation() == 'Old.'
	assert before.hover(app, offset)?.documentation() == 'Old.'
	assert old.range == before.definition(app, offset)?.source
}

fn hover_project(content string) (&Project, FileId) {
	mut store := Store.new()
	id := store.open('untitled:hover', 1, content) or { panic(err) }
	view := store.view(id) or { panic(err) }
	mut registry := Registry.new(id)
	file := File.new(view.text) or { panic(err) }
	source := file.source(view, mut registry) or { panic(err) }
	inputs := [Module[Source]{'app', [source]}]
	return Project.new(view.revision, inputs) or { panic(err) }, id
}

fn test_hover_parameters_keep_grouping_and_ignore_discarded_names() {
	content := 'fn f(_, a, b int, @type string) { use(a)\nuse(b)\nuse(@type) }'
	project, file := hover_project(content)
	for query in ['a)', 'b)'] {
		hover := project.hover(file, content.index(query)?)?
		assert hover.signature() == 'parameter _, a, b int'
	}
	escaped := project.hover(file, content.index('@type)')?)?
	assert escaped.signature() == 'parameter @type string'
	assert project.hover(file, content.index('_')?) == none
}

fn test_hover_members_use_actual_declarations_and_preserve_aliases() {
	content := '// Base.\nstruct Base {\n// Value.\nvalue int\n}\n' +
		'// Method.\nfn (b Base) read() int { return b.value }\n' +
		'// Alias.\ntype Alias = Base\nstruct Box { Base }\n' +
		'fn f(x Box, y Alias) { x.value\nx.read()\nx.Base\ny.value }'
	project, file := hover_project(content)
	expected := {
		'value\nx':  'value int'
		'read()\nx': 'fn (b Base) read() int'
		'Base\ny':   'Base'
		'Alias)':    'type Alias = Base'
	}
	for query, signature in expected {
		hover := project.hover(file, content.index(query)?)?
		assert hover.signature() == signature
	}
	field := project.hover(file, content.last_index('value')?)?
	assert field.documentation() == 'Value.'
	method := project.hover(file, content.last_index('read')?)?
	assert method.documentation() == 'Method.'
}

fn test_hover_body_lookup_uses_identity_instead_of_overlapping_owner_ranges() {
	content := 'fn f[T](value struct {\n' +
		'cb fn(T) T = fn (p T) T { return p }\n' +
		'}) { use(value) }\n' +
		'__global cb = fn recovered int) { local := 1\nuse(local) }'
	project, file := hover_project(content)
	parameter := project.hover(file, content.index('p }')?)?
	assert parameter.signature() == 'parameter p T'
	outer := project.hover(file, content.index('value)')?)?
	assert outer.signature().starts_with('parameter value struct {')
	local := project.hover(file, content.last_index('local')?)?
	assert local.signature() == 'variable local'
}
