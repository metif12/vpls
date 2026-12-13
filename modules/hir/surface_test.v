module hir

import modules.parser { EntryPoint }
import modules.syntax { Kind, Tree }
import modules.vfs { FileId }

fn surface_tree(source string) &Tree {
	return (EntryPoint.file.source(source) or { panic(err) }).tree
}

fn lower(source string) Surface {
	return Surface.lower(surface_tree(source))
}

fn test_body_identity_selects_outer_declarations_with_nested_containers() {
	content := 'import lib { Entry }\n' +
		'$for field in T.fields { fn generated() {} }\n' +
		'$if linux { fn active(seed int) { use(seed) } }\n' +
		'struct Pair { left int\nright int }\nfn tail() {}'
	mut registry := Registry{ file: FileId(1) }
	index := registry.revise(surface_tree(content))
	mut owners := map[string]BodyId{}
	for slot, item in index.surface.items {
		name := item.names[0] or { continue }
		owners[name] = BodyId(index.id(slot).ordinal)
	}
	imported := content.index('Entry')?
	import_id := index.owner(Span{imported, imported})?
	assert index.item(import_id.item)?.kind == .import_declaration
	header := content.index('T.fields')?
	assert index.owner(Span{header, header}) == none
	cases := {
		'fn generated': 'generated'
		'fn active':    'active'
		'use(seed)':    'active'
		'left int':     'Pair'
		'right int':    'Pair'
		'fn tail':      'tail'
	}
	for fragment, owner in cases {
		offset := content.index(fragment)?
		region := index.owner(Span{offset, offset})?
		assert region.body == owners[owner]
	}
	left := content.index('left int')?
	field := index.owner(Span{left, left})?
	assert index.item(field.item)?.names == ['left']
	assert field.body == owners['Pair']
	assert index.owner(Span{0, content.len}) == none
	assert index.owner(Span{content.len, content.len}) == none
}

fn test_position_changes_keep_shared_identity_storage_owned_by_the_file() {
	declarations := []string{len: 1024, init: 'fn f${index}() {}'}
	content := declarations.join('\n')
	mut registry := Registry{ file: FileId(1) }
	before := registry.revise(surface_tree(content))
	after := registry.revise(surface_tree('\n' + content))
	assert before.same_declarations(after)
	assert before.surface.items.data == after.surface.items.data
}

fn test_unchanged_declarations_share_their_origin_arrays() {
	mut revisions := parser.ParseBuffer{}
	content := 'fn first() {}\nfn other() {}'
	parsed := EntryPoint.declarations.source(content)!
	before := Surface.lower(parsed.tree)
	updated := revisions.revise(parsed, content.replace('first', 'prior'))!
	after := before.revise(parsed.tree, updated.tree)
	after_expected := Surface.lower(updated.tree)
	assert after.items == after_expected.items
	assert after.origins == after_expected.origins
	before_expected := Surface.lower(parsed.tree)
	assert before.items == before_expected.items
	assert before.origins == before_expected.origins
	prior_names := before.origins[1].selections(.declaration)
	assert after.origins[1].selections(.declaration).data == prior_names.data
}

fn test_incremental_surfaces_preserve_facts_and_refresh_locations() {
	mut revisions := parser.ParseBuffer{}
	content := 'module app\nimport net.http as web\n' +
		'// docs\nstruct Item { value int }\n' +
		'fn (item Item) read[T](x T) T { return x }\nfn tail() {}'
	parsed := EntryPoint.declarations.source(content)!
	initial := Surface.lower(parsed.tree)
	variants := [
		'// heading\n' + content,
		content + '\n// trailing',
		content.replace('// docs', '// newer documentation'),
		content.replace('// docs', '/* docs */'),
		content.replace('value int', 'value string'),
		content.replace('return x', 'copy := x\nreturn copy'),
		content.replace('struct Item', 'fn added() {}\nstruct Item'),
		content.replace('import net.http as web\n', ''),
		content.replace('fn tail() {}', 'fn tail('),
	]
	for text in variants {
		updated := revisions.revise(parsed, text)!
		actual := initial.revise(parsed.tree, updated.tree)
		expected := Surface.lower(updated.tree)
		assert actual.items == expected.items, text
		assert actual.origins == expected.origins
		initial_expected := Surface.lower(parsed.tree)
		assert initial.items == initial_expected.items
		assert initial.origins == initial_expected.origins
	}
	updated := revisions.revise(parsed, content + '\n// trailing')!
	reused := initial.revise(parsed.tree, updated.tree)
	assert reused.items.data == initial.items.data
	mut registry := Registry{ file: FileId(9) }
	before := registry.revise(parsed.tree)
	after := registry.revise(updated.tree)
	assert voidptr(before) != voidptr(after)
	assert before.same_declarations(after)
	assert before.surface.origins != after.surface.origins
	assert before.surface.items == after.surface.items
}

fn test_suffix_updates_preserve_shared_facts_and_rebase_nested_items() {
	mut revisions := parser.ParseBuffer{}
	content := 'import os\nstruct First { value int }\n' +
		'fn prefix() {}\nstruct Last { nested struct { name string } }\n' +
		'fn tail() int { return 1 }'
	mut parsed := EntryPoint.declarations.source(content)!
	mut surface := Surface.lower(parsed.tree)
	initial := surface
	broken := 'vue\ndump(\nvue\n)\nconst limit = '
	forms := [
		content + '\n// trailing\n',
		content.replace('return 1', 'return 100'),
		content.replace('name string', 'name int'),
		content.replace('fn tail() int', 'fn tail() string'),
		content.replace('fn tail() int { return 1 }', ''),
		content + '\nimport time\nstruct Added { value bool }',
		broken + '2 + 3\n__global pub interface ',
		broken + 'li__global pub interface ',
		'fn f\nfn w fn s fn m}\n//b\nenum',
		'fn m\nfn w]fn s fn m{{{}}}b\nenum',
	]
	for step, source in forms {
		updated := revisions.revise(parsed, source)!
		revised := surface.revise(parsed.tree, updated.tree)
		revised_expected := Surface.lower(updated.tree)
		assert revised.items == revised_expected.items
		assert revised.origins == revised_expected.origins
		if step < 2 {
			assert revised.items.data == initial.items.data
			assert revised.imports == initial.imports
		}
		initial_expected := lower(content)
		assert initial.items == initial_expected.items
		assert initial.origins == initial_expected.origins
		parsed = updated
		surface = revised
	}
}

fn test_incremental_surface_reuse_retains_nested_and_conditional_scopes() {
	mut revisions := parser.ParseBuffer{}
	header := '// type\nstruct Outer {\n'
	content := header + '// field\ninner struct { n int }\n}\n' +
		'$if linux { fn chosen() {} } $else { fn other() {} }\n' +
		'const maker = fn () int { return 1 }\nfn tail() {}'
	parsed := EntryPoint.file.source(content)!
	before := Surface.lower(parsed.tree)
	variants := [
		'\n// prefix\n' + content,
		content + '\n// tail',
		content.replace('// type', '// documentation\n// extended'),
		content.replace('n int', 'n string'),
		content.replace('linux', 'windows'),
		content.replace('return 1', 'return 2'),
		content.replace('fn tail() {}', '@[deprecated]\nfn tail() {}'),
	]
	for text in variants {
		updated := revisions.revise(parsed, text)!
		actual := before.revise(parsed.tree, updated.tree)
		actual_expected := Surface.lower(updated.tree)
		assert actual.items == actual_expected.items, text
		assert actual.origins == actual_expected.origins
	}
}

fn test_incremental_surface_preserves_missing_declaration_children() {
	mut revisions := parser.ParseBuffer{}
	forms := [
		'__global',
		'$if linux',
		'$for method in T.methods',
		'$if linux {} $else',
		'struct A { $if linux',
		'$if linux\nfn following() {}',
		'$match flag { else',
	]
	for content in forms {
		parsed := EntryPoint.declarations.source(content)!
		before := Surface.lower(parsed.tree)
		same := before.revise(parsed.tree, parsed.tree)
		assert same.items == before.items, content
		assert same.origins == before.origins, content
		updated := revisions.revise(parsed, '// heading\n' + content)!
		actual := before.revise(parsed.tree, updated.tree)
		actual_expected := Surface.lower(updated.tree)
		assert actual.items == actual_expected.items, content
		assert actual.origins == actual_expected.origins
	}
}

fn test_registry_reuses_facts_and_preserves_each_source_map() {
	mut registry := Registry{ file: FileId(1) }
	content := 'struct Item { value int }\nfn work() int { return 1 }'
	before := registry.revise(surface_tree(content))
	updated := '// 😀\n' + content.replace('return 1', 'return 2')
	after := registry.revise(surface_tree(updated))
	assert before.same_declarations(after)
	before_facts := voidptr(before.surface.SharedDeclarations)
	after_facts := voidptr(after.surface.SharedDeclarations)
	assert before_facts == after_facts
	assert before.surface.items.data == after.surface.items.data
	assert before.same_declarations(after)
	assert before.surface.origins != after.surface.origins
	assert before.surface.origins[0].range.start == 0
	assert after.surface.origins[0].range.start == '// 😀\n'.len
	changed_text := updated.replace('value int', 'renamed string')
	changed := registry.revise(surface_tree(changed_text))
	assert !after.same_declarations(changed)
	changed_facts := voidptr(changed.surface.SharedDeclarations)
	assert after_facts != changed_facts
	assert !changed.same_declarations(before)
	assert before.surface.items == lower(content).items
}

fn test_surface_separates_positions_bodies_and_declaration_facts() {
	before := lower('fn f(x int) int { return x }\nconst size = 2')
	after := lower('// 😀\nfn f( x /*中*/ int ) int { return x + 1 }\n' +
		'const size = 2')
	assert before.items == after.items
	assert before.origins != after.origins
	assert before.items.len == 2
	assert before.items[0].names == ['f']
	assert before.items[1].names == ['size']
	assert before.origins[0].signature.Span == Span{0, 15}
	assert before.origins[1].signature.Span == before.origins[1].range
	assert before.items != lower('fn f(x string) int {}\nconst size = 2').items
	assert before.items == lower('fn f(x int) int {}\nconst size = 3').items
}

fn test_surface_records_semantic_owners_and_visibility_once() {
	prefix := 'module sample\nimport net.http as web { Request }\n'
	source := prefix + '@[heap]\npub struct Data {\npub mut:\n x, y int\n}\n' +
		'$if linux { fn work() {} } $else { fn work() {} }'
	surface := lower(source)
	expected := [
		Kind.import_declaration,
		.struct_declaration,
		.field_declaration,
		.function_declaration,
		.function_declaration,
	]
	assert surface.items.map(it.kind) == expected
	assert surface.items.map(it.parent) == [-1, -1, 1, -1, -1]
	assert surface.origins[2].selections(.declaration).len == 2
	assert surface.items[1].modifiers.has(.exported)
	assert surface.items[2].modifiers.has(.exported)
	assert surface.items[3].modifiers.has(.conditional)
	assert surface.items[4].modifiers.has(.conditional)
	unchanged := [
		source.replace('sample', 'other'),
		source.replace('heap', 'noinit'),
		source.replace('linux', 'windows'),
	]
	changed := [
		source.replace('web', 'client'),
		source.replace('Request', 'Response'),
		source.replace('pub mut:', 'mut:'),
	]
	for variant in unchanged {
		assert surface.items == lower(variant).items
	}
	for variant in changed {
		assert surface.items != lower(variant).items
	}
}

fn test_declaration_facts_exclude_unmodeled_value_and_body_syntax() {
	pairs := {
		'const f = fn () int { return 1 }': 'const f = fn () int { return 2 }'
		'const s = "a b"':                  'const s = "ab"'
		'const f = fn () { type A = int }': 'const f = fn () { type B = int }'
		'struct S { x int = 1 }':           'struct S { x int = 2 }'
		'type F = fn (int) bool':           'type F = fn (string) bool'
	}
	for before, after in pairs {
		assert lower(before).items == lower(after).items
	}
	assert lower('fn f() { type Hidden = int }').items.len == 1
	assert lower('const f = fn () { type Hidden = int }').items.len == 1
}

fn test_surface_keeps_missing_names_and_deep_anonymous_types() {
	broken := lower('fn () {}\nstruct {}')
	assert broken.items[0].names.len == 0
	assert broken.items[0].kind == .function_declaration
	depth := 3000
	source := 'struct Root { ' + 'next struct { '.repeat(depth) +
		'value int' + ' }'.repeat(depth + 1)
	surface := lower(source)
	assert surface.items.len == depth + 2
	mut registry := Registry{ file: FileId(0) }
	index := registry.revise(surface_tree(source))
	assert registry.revise(surface_tree(source)).same_declarations(index)
	for slot, item in surface.items {
		assert item.parent < slot
		assert surface.origins[slot].range.end <= source.len
	}
}

fn test_signature_changes_retire_the_declaration_generation() {
	content := 'struct Row { value int }\nfn use(x int) int {}\nconst size = 1'
	updated := content.replace('value int', 'renamed string')
	mut registry := Registry{ file: FileId(1) }
	before := registry.revise(surface_tree(content))
	after := registry.revise(surface_tree(updated))
	assert !before.same_declarations(after)
	before_expected := lower(content)
	assert before.surface.items == before_expected.items
	assert before.surface.origins == before_expected.origins
	after_expected := lower(updated)
	assert after.surface.items == after_expected.items
	assert after.surface.origins == after_expected.origins
	assert before.surface.origins != after.surface.origins
}

fn test_result_slots_participate_in_declaration_identity() {
	mut registry := Registry{ file: FileId(1) }
	original := 'fn pair[T]() (T, []T) {}'
	first := registry.revise(surface_tree(original))
	moved := registry.revise(surface_tree('\n' + original))
	assert first.same_declarations(moved)
	changes := ['([]T, T)', '(T, T)', '?(T, []T)', '!(T, []T)', 'T']
	for signature in changes {
		source := original.replace('(T, []T)', signature)
		next := registry.revise(surface_tree(source))
		assert lower(original).items != next.surface.items
		assert !first.same_declarations(next)
	}
}

fn test_declaration_changes_retire_all_old_ids_without_mutating_snapshots() {
	mut registry := Registry{ file: FileId(1) }
	before := registry.revise(surface_tree('fn a() {}\nfn b(x int) {}'))
	changed_tree := surface_tree('fn c() {}\nfn b(x string) {}\nfn a() {}')
	after := registry.revise(changed_tree)
	assert after.item(before.id(1)) == none
	assert after.item(before.id(0)) == none
	assert before.item(after.id(0)) == none
	assert before.origin(before.id(0))?.selections(.declaration) == [Span{3, 4}]
	assert after.origin(after.id(2))?.selections(.declaration) != [Span{3, 4}]
	assert before.origin(after.id(0)) == none
	removed := registry.revise(surface_tree('fn c() {}'))
	assert removed.origin(before.id(0)) == none
	recreated := registry.revise(surface_tree('fn a() {}\nfn c() {}'))
	assert recreated.id(0) != before.id(0)
	assert recreated.item(removed.id(0)) == none
}

fn test_identity_distinguishes_files_containers_and_receivers() {
	mut first := Registry{ file: FileId(1) }
	mut second := Registry{ file: FileId(2) }
	source := 'fn (a A) read() int {}\nfn (b B) read() int {}'
	old := first.revise(surface_tree(source))
	other := second.revise(surface_tree(source))
	assert old.id(0) != other.id(0)
	assert old.origin(other.id(0)) == none
	changed := 'fn (renamed B) read() string {}\nfn (a A) read() int {}'
	current := first.revise(surface_tree(changed))
	assert current.item(old.id(0)) == none
	assert current.item(old.id(1)) == none
	assert old.surface.items[0].method?.receiver.name == 'A'
	assert old.surface.items[1].method?.receiver.name == 'B'
}

fn test_identity_tracks_duplicate_occurrences_and_conditional_owners() {
	mut registry := Registry{ file: FileId(0) }
	source := '\$if linux { fn f() {} } \$else { fn f() {} }'
	before := registry.revise(surface_tree(source))
	after := registry.revise(surface_tree('// 中\n' + source))
	assert after.same_declarations(before)
	assert before.id(0) != before.id(1)
	windows := source.replace('linux', 'windows')
	changed := registry.revise(surface_tree(windows))
	assert changed.same_declarations(before)
	assert changed.id(1) == before.id(1)
	duplicates := registry.revise(surface_tree('fn f() {}\nfn f() {}'))
	repeated := registry.revise(surface_tree('fn f() {}\nfn f() { return }'))
	assert duplicates.same_declarations(repeated)
}

fn test_member_insertions_publish_a_new_complete_generation() {
	mut registry := Registry{ file: FileId(0) }
	before := registry.revise(surface_tree('struct S { x int }'))
	after := registry.revise(surface_tree('struct S { y string\n x int }'))
	assert before.id(0) != after.id(0)
	assert after.item(before.id(1)) == none
	assert after.surface.items[2].names == before.surface.items[1].names
	conditional := '\$if linux { fn a() {} }'
	old := registry.revise(surface_tree(conditional))
	inserted := conditional.replace('fn a()', 'fn b() {}\nfn a()')
	new := registry.revise(surface_tree(inserted))
	assert old.id(0) != new.id(0)
	assert new.item(old.id(0)) == none
	assert new.surface.items[1].names == old.surface.items[0].names
}

fn test_declaration_facts_track_nominal_types_and_constraints() {
	pairs := {
		'struct S { X }':      'struct S { Y }'
		'fn f() Row {}':       'fn f() Other {}'
		'struct S { x Row }':  'struct S { x Other }'
		'fn f[T](x T) {}':     'fn f[U](x U) {}'
		'fn (s Row) get() {}': 'fn (s Other) get() {}'
	}
	for before, after in pairs {
		assert lower(before).items != lower(after).items
	}
}

fn test_grouped_foreign_and_generic_declarations_keep_names_and_receivers() {
	source := 'module api\n' +
		'__global ( count int; C.status int )\n' +
		'fn C. /* comment */ puts(s &char) int\n' +
		'fn (v Box[T]) get[T](fallback T) T {}\n' +
		'struct Pair { x, y int }\n' +
		'interface Reader { read() !string }\n' +
		'enum State { ready; done }'
	surface := lower(source)
	named := surface.items.filter(it.names.len > 0)
	expected := [
		'count',
		'C.status',
		'C.puts',
		'get',
		'Pair',
		'x,y',
		'Reader',
		'read',
		'State',
		'ready',
		'done',
	]
	assert named.map(it.names.join(',')) == expected
	assert named[3].modifiers.has(.method)
	assert !named[2].modifiers.has(.method)
	assert named[7].kind == .interface_method
}

fn test_generic_parameter_names_are_owned_by_their_declaration() {
	empty := ?&TypeParameters(empty_parameters)
	sources := [
		'fn f[T, @U](value T) U {}',
		'struct Box[T, @U] { value T }',
		'union Either[T, @U] { value T }',
		'interface Map[T, @U] { apply(value T) U }',
		'type Pair[T, @U] = map[T]U',
		'fn C.convert[T, @U](value T) U',
	]
	for source in sources {
		parsed := EntryPoint.file.source(source)!
		assert parsed.diagnostics.len == 0, source
		surface := Surface.lower(parsed.tree)
		parameters := surface.items[0].parameters?
		assert parameters.names == ['T', 'U']
		positions := surface.origins[0].selections(.parameter)
		assert positions.len == 2
		assert source[positions[0].start..positions[0].end] == 'T'
		assert source[positions[1].start..positions[1].end] == '@U'
		assert surface.items[1..].all(it.parameters == empty)
	}
}

fn test_generic_parameters_keep_positions_out_of_semantic_facts() {
	source := 'struct Box[T, U] { value T }'
	before := lower(source)
	changed := '// 😀\n' + source.replace('T, U', 'T /* 中 */,\n U')
	after := lower(changed)
	assert before.items == after.items
	prior_positions := before.origins[0].selections(.parameter)
	assert prior_positions != after.origins[0].selections(.parameter)
	mut registry := Registry{ file: FileId(1) }
	first := registry.revise(surface_tree(source))
	second := registry.revise(surface_tree(changed))
	assert first.same_declarations(second)
	assert first.item(first.id(0))? == before.items[0]
	assert second.item(first.id(0))? == after.items[0]
	assert first.surface.origins == before.origins
}

fn test_incomplete_parameter_lists_are_not_published_as_valid_names() {
	cases := {
		'fn f[T, U]() {}':  true
		'fn f[T,]() {}':    true
		'fn f[^a, T]() {}': true
		'fn f[T U]() {}':   true
		'fn f[T, U() {}':   false
		'fn f[]() {}':      false
		'fn f[T, 42]() {}': false
		'fn f[^, T]() {}':  true
	}
	for source, complete in cases {
		surface := lower(source)
		parameters := surface.items[0].parameters
		assert (parameters != none) == complete, source
		positions := surface.origins[0].selections(.parameter)
		if parameters == none {
			assert positions.len == 0
			continue
		}
		names := parameters?
		assert names.names.len == positions.len
	}
	lifetime := lower('fn f[^a, T]() {}').items[0].parameters?
	assert lifetime.names == ['T']
	for names in ['T, T', 'T, @T', 'int', '_'] {
		assert lower('fn f[${names}]() {}').items[0].parameters == none
	}
}

fn test_releasing_registry_history_does_not_reuse_declaration_ids() {
	mut registry := Registry{ file: FileId(21) }
	tree := surface_tree('struct Item {}')
	before := registry.revise(tree)
	registry = Registry{ file: FileId(21) }
	after := registry.revise(tree)
	assert before.id(0) != after.id(0)
	assert before.item(before.id(0))?.names == ['Item']
}

fn test_declaration_type_hints_ignore_bodies_positions_and_type_arguments() {
	content := 'struct Box[T] { plain Leaf\nnext &api.Leaf[T]\n' +
		'generic T\nsequence []Leaf\noptional ?Leaf }\n' +
		'fn make() api.Leaf[int] { return api.Leaf[int]{} }\n' +
		'fn multiple() (Leaf, Leaf) {}\nfn fallible() !Leaf {}'
	before := lower(content)
	after := lower('// 中😀\n' + content.replace('api.', 'api. /*中*/ '))
	assert before.items == after.items
	expected := {
		'plain':    'Leaf'
		'next':     'Leaf'
		'generic':  'T'
		'make':     'Leaf'
		'sequence': 'Leaf'
		'optional': 'Leaf'
		'fallible': 'Leaf'
	}
	qualifiers := {
		'next': 'api'
		'make': 'api'
	}
	mut found := 0
	for item in before.items {
		hint := item.typ[TypeHint]() or { continue }
		found++
		name := item.names[0]
		assert hint.name == expected[name]
		assert hint.qualifier == qualifiers[name]
	}
	assert found == expected.len
}

fn test_method_hints_separate_receiver_identity_from_name_selection() {
	content := 'struct Store {}\nfn Store.make() Store {}\n' +
		'fn (s &Store) read() Store {}\ninterface Reader { read() Store }'
	before := lower(content)
	after := lower(content.replace('.', ' /*中*/ .'))
	assert before.items == after.items
	assert before.items[1].names == ['make']
	assert before.items[1].modifiers.has(.method)
	assert before.items[1].method?.kind == .static_function
	assert before.items[1].method?.receiver.name == 'Store'
	assert before.items[2].method?.kind == .instance
	assert before.items[2].method?.receiver.shape.head() == .reference
	span := before.origins[1].selections(.declaration)[0]
	assert content[span.start..span.end] == 'make'
}

fn test_generic_constraints_do_not_become_parameter_names() {
	source := 'fn f[T pkg.Named, U Numeric](value T) U {}'
	surface := lower(source)
	parameters := surface.items[0].parameters?
	assert parameters.names.len == 2
	assert parameters.names[0] == 'T'
	assert parameters.names[1] == 'U'
	spans := surface.origins[0].selections(.parameter)
	assert spans.map(source[it.start..it.end]) == ['T', 'U']
}

fn test_unmodeled_literal_sizes_do_not_change_declaration_facts() {
	for length in [1, 127, 128, 16383, 16384] {
		value := 'x'.repeat(length)
		before := lower('const a = "${value}"')
		trivia := lower('const /* 😀 */ a = "${value}"')
		different := lower('const a = "${value}x"')
		assert before.items == trivia.items
		assert before.items == different.items
	}
}

fn test_documentation_stops_at_blank_lines_and_inline_comments() {
	prefixes := {
		'// doc\n':                  '// doc'
		'// old\n\n// doc\n':        '// doc'
		'// old\n\n':                ''
		'/* block */\n// doc\n':     '// doc'
		'fn other() {} // inline\n': ''
		'fn other() {}\n// doc\n':   '// doc'
	}
	for prefix, expected in prefixes {
		content := prefix + 'fn target() {}'
		tree := EntryPoint.declarations.source(content)!.tree
		surface := Surface.lower(tree)
		origin := surface.origins[surface.items.len - 1].documentation
		assert content[origin.start..origin.end] == expected
	}
}

fn test_documentation_boundaries_follow_all_line_endings() {
	mut revisions := parser.ParseBuffer{}
	for newline in ['\n', '\r', '\r\n'] {
		mut lines := ['// detached', '', 'fn first() {}']
		lines << ['// attached', 'fn next() {}']
		content := lines.join(newline)
		parsed := EntryPoint.file.source(content)!
		surface := Surface.lower(parsed.tree)
		assert surface.origins[0].documentation == Span{}
		start := content.index('// attached')?
		assert surface.origins[1].documentation == Span{start, start + 11}
		updated := revisions.revise(parsed, content + newline)!
		incremental := surface.revise(parsed.tree, updated.tree)
		incremental_expected := Surface.lower(updated.tree)
		assert incremental.items == incremental_expected.items
		assert incremental.origins == incremental_expected.origins
	}
}

fn test_shared_position_buffers_preserve_old_and_shifted_surfaces() {
	mut revisions := parser.ParseBuffer{}
	items := []string{len: 512, init: 'fn f${index}[T](x T) T { return x }'}
	content := items.join('\n')
	mut parsed := EntryPoint.declarations.source(content)!
	mut current := Surface.lower(parsed.tree)
	initial := current
	for step in 1 .. 9 {
		text := '// heading\n'.repeat(step) + content
		next := revisions.revise(parsed, text)!
		current = current.revise(parsed.tree, next.tree)
		current_expected := Surface.lower(next.tree)
		assert current.items == current_expected.items
		assert current.origins == current_expected.origins
		initial_expected := lower(content)
		assert initial.items == initial_expected.items
		assert initial.origins == initial_expected.origins
		parsed = next
	}
}

fn test_tail_position_updates_preserve_unchanged_origins() {
	mut revisions := parser.ParseBuffer{}
	items := []string{len: 512, init: 'fn f${index}() {}'}
	content := items.join('\n')
	mut parsed := EntryPoint.declarations.source(content)!
	mut surface := Surface.lower(parsed.tree)
	initial := surface
	prefix := initial.origins[0]
	for version in 1 .. 65 {
		text := content + '\n// tail'.repeat(version)
		next := revisions.revise(parsed, text)!
		surface = surface.revise(parsed.tree, next.tree)
		surface_expected := Surface.lower(next.tree)
		assert surface.items == surface_expected.items
		assert surface.origins == surface_expected.origins
		assert surface.origins[0] == prefix
		initial_expected := lower(content)
		assert initial.items == initial_expected.items
		assert initial.origins == initial_expected.origins
		parsed = next
	}
}

fn test_declaration_strings_do_not_retain_input_text() {
	content := 'struct Item {}\n' +
		'fn (item Item) first(value int) int { return value }\n' +
		'fn second() {}'
	surface := lower(content)
	start := uint(content.str)
	end := start + uint(content.len)
	mut names := []string{}
	mut values := []string{}
	for item in surface.items {
		names << item.names
		values << item.names
		parameters := item.parameters or { continue }
		values << parameters.names
	}
	for item in surface.items {
		if hint := item.typ[TypeHint]() {
			values << hint.name
			values << hint.qualifier
		}
		if method := item.method { values << method.receiver.name }
	}
	assert names == ['Item', 'first', 'second']
	for value in values {
		if value.len == 0 {
			continue
		}
		address := uint(value.str)
		assert address < start || address >= end
	}
	method := surface.items.filter(it.kind == .function_declaration)[0]
	assert method.modifiers.has(.method)
}

fn test_signature_templates_preserve_builtin_shapes_and_qualified_names() {
	content := 'struct Box { raw int\nsequence []string\n' +
		'borrowed api.int\nmember Row }\nfn count() int {}'
	surface := lower(content)
	mut names := []string{}
	mut hints := []TypeHint{}
	for item in surface.items {
		hint := item.typ[TypeHint]() or { continue }
		names << item.names[0]
		hints << *hint
	}
	assert names == ['raw', 'sequence', 'borrowed', 'member', 'count']
	assert hints.map(it.name) == ['int', 'string', 'int', 'Row', 'int']
	assert hints.map(it.qualifier) == ['', '', 'api', '', '']
	assert hints[1].shape.head() == .array
}

fn test_declaration_layout_checks_nested_facts_and_updates_documentation() {
	mut revisions := parser.ParseBuffer{}
	content := 'struct Box[T] {\n// field\nvalue T\n}\n' +
		'// function\nfn (box Box[T]) get[T](fallback T) T { return fallback }'
	parsed := EntryPoint.declarations.source(content)!
	surface := Surface.lower(parsed.tree)
	cases := {
		content.replace('\n', '\r\n'):                       true
		content.replace('// field', '// updated\n// field'): true
		content.replace('// function', '// detached\n\n'):   true
		content.replace('value T', 'renamed T'):             false
		content.replace('value T', 'value &T'):              false
		content.replace('Box[T])', '&Box[T])'):              false
	}
	facts := voidptr(surface.SharedDeclarations)
	for source, unchanged in cases {
		after := revisions.revise(parsed, source)!
		updated := surface.revise(parsed.tree, after.tree)
		updated_expected := Surface.lower(after.tree)
		assert updated.items == updated_expected.items
		assert updated.origins == updated_expected.origins
		assert (surface.items == updated.items) == unchanged
		surface_expected := Surface.lower(parsed.tree)
		assert surface.items == surface_expected.items
		assert surface.origins == surface_expected.origins
		if !unchanged {
			continue
		}
		assert voidptr(updated.SharedDeclarations) == facts
	}
}

fn test_projection_rollback_preserves_reused_prefix_and_deleted_suffix() {
	mut revisions := parser.ParseBuffer{}
	content := 'fn prefix() {}\nstruct Box {\nvalue int\n}\nfn suffix() {}\n'
	crlf := content.replace('\n', '\r\n')
	changed := crlf.replace('value int', 'value string')
	deleted := crlf.all_before('fn suffix')
	extended := crlf + 'fn inserted() {}\r\n'
	parsed := EntryPoint.declarations.source(content)!
	surface := Surface.lower(parsed.tree)
	for source in [changed, deleted, extended, ''] {
		after := revisions.revise(parsed, source)!
		updated := surface.revise(parsed.tree, after.tree)
		updated_expected := Surface.lower(after.tree)
		assert updated.items == updated_expected.items
		assert updated.origins == updated_expected.origins
		surface_expected := Surface.lower(parsed.tree)
		assert surface.items == surface_expected.items
		assert surface.origins == surface_expected.origins
	}
}

fn test_invalid_declaration_does_not_reuse_the_wrong_suffix_facts() {
	mut revisions := parser.ParseBuffer{}
	declarations := [
		'fn f0(value int) { call(value) }',
		'fn f1(value fn (int) bool) { call(value) }',
		'fn f2(value int) { call(value) }',
		'fn f3(value int) { call(value) }',
		'fn f4(value ?[]int) { call(value) }',
		'fn f5(value fn (int) bool) { call(value) }',
		'fn f6(value string) { call(value) }',
		'fn f7(value int) { call(value) }',
		'fn f8(value int) { call(value) }',
		'fn f9(value int) { call(value) }',
	]
	content := declarations.join('\n')
	parsed := EntryPoint.file.source(content)!
	before := Surface.lower(parsed.tree)
	invalid := u8(26).ascii_str() + 'n f3'
	updated := revisions.revise(parsed, content.replace('fn f3', invalid))!
	after := before.revise(parsed.tree, updated.tree)
	expected := [
		'f0',
		'f1',
		'f2',
		'f4',
		'f5',
		'f6',
		'f7',
		'f8',
		'f9',
	]
	assert after.items.map(it.names[0]) == expected
	after_expected := Surface.lower(updated.tree)
	assert after.items == after_expected.items
	assert after.origins == after_expected.origins
	before_expected := Surface.lower(parsed.tree)
	assert before.items == before_expected.items
	assert before.origins == before_expected.origins
}

fn test_delayed_index_queries_keep_their_own_tree_and_declaration_generation() {
	mut registry := Registry{ file: FileId(3) }
	first := 'fn same() {}'
	mut before := registry.capture(surface_tree(first))
	assert before.ready == none
	mut moved := registry.capture(surface_tree('\n' + first))
	mut renamed := registry.capture(surface_tree('fn other() {}'))
	latest := renamed.index()
	middle := moved.index()
	original := before.index()
	assert original.id(0) == middle.id(0)
	assert latest.id(0) != middle.id(0)
	assert original.surface.origins[0].range.start == 0
	assert middle.surface.origins[0].range.start == 1
	assert original.surface.items[0].names == ['same']
	assert latest.surface.items[0].names == ['other']
}

fn test_constant_signatures_track_types_independently_of_literal_data() {
	before := lower("const colors = {'a': Tone.red, 'b': .blue}")
	revised := lower("const colors = {'b': Tone.blue, 'c': Tone.red}")
	assert before.items[0].typ[ConstantType]() != none
	assert before.items == revised.items
	changes := [
		"const colors = {'a': Light.red, 'b': .blue}",
		"const colors = {'a': Tone.red, 'b': .absent}",
		'const colors = [Tone.red, .blue]',
		"const colors = {'a': Tone.red, 'b': unresolved()}",
	]
	for change in changes {
		assert before.items != lower(change).items
	}
}
