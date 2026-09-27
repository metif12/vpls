module hir

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import modules.vfs { FileId }

fn lower(source string) Surface {
	parsed := Parse.file(Lexed.new(source)) or { panic(err) }
	return Surface.lower(parsed.tree)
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
	assert before.origins[0].body?.start == 16
	assert before.origins[1].body == none
	assert before.items != lower('fn f(x string) int {}\nconst size = 2').items
	assert before.items != lower('fn f(x int) int {}\nconst size = 3').items
}

fn test_surface_retains_conditions_imports_attributes_and_sections() {
	source := 'module sample\nimport net.http as web { Request }\n' +
		'@[heap]\npub struct Data {\npub mut:\n x, y int\n}\n' +
		'\$if linux { fn work() {} } \$else { fn work() {} }'
	surface := lower(source)
	expected := [
		Kind.module_declaration,
		.import_declaration,
		.struct_declaration,
		.member_list,
		.member_section,
		.field_declaration,
		.comptime_if,
		.comptime_block,
		.function_declaration,
		.comptime_block,
		.function_declaration,
	]
	assert surface.items.map(it.kind) == expected
	assert surface.items.map(it.parent) == [-1, -1, -1, 2, 3, 3, -1, 6, 7, 6, 9]
	assert surface.items[5].names == ['x', 'y']
	assert surface.origins[5].names.len == 2
	variants := [
		source.replace('sample', 'other'),
		source.replace('web', 'client'),
		source.replace('Request', 'Response'),
		source.replace('heap', 'noinit'),
		source.replace('pub mut:', 'mut:'),
		source.replace('linux', 'windows'),
	]
	for variant in variants {
		assert lower(variant).items != surface.items
	}
}

fn test_surface_preserves_initializer_bodies_and_token_boundaries() {
	pairs := {
		'const f = fn () int { return 1 }': 'const f = fn () int { return 2 }'
		'const s = "a b"':                  'const s = "ab"'
		'const f = fn () { type A = int }': 'const f = fn () { type B = int }'
		'struct S { x int = 1 }':           'struct S { x int = 2 }'
		'type F = fn (int) bool':           'type F = fn (string) bool'
	}
	for before, after in pairs {
		assert lower(before).items != lower(after).items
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
	assert surface.items.len == depth * 3 + 3
	mut registry := Registry.new(FileId(0))
	index := registry.update(surface)!
	assert registry.update(surface)!.ids == index.ids
	for slot, item in surface.items {
		assert item.parent < slot
		assert surface.origins[slot].range.end <= source.len
	}
}

fn test_identity_survives_unrelated_insertions_moves_and_signature_changes() {
	mut registry := Registry.new(FileId(1))
	before := registry.update(lower('fn a() {}\nfn b(x int) {}'))!
	after := registry.update(lower('fn c() {}\nfn b(x string) {}\nfn a() {}'))!
	assert after.ids[1] == before.ids[1]
	assert after.ids[2] == before.ids[0]
	assert after.ids[0] !in before.ids
	assert before.origin(before.ids[0])?.names == [Span{3, 4}]
	assert after.origin(before.ids[0])?.names != [Span{3, 4}]
	assert before.origin(after.ids[0]) == none
	removed := registry.update(lower('fn c() {}'))!
	assert removed.origin(before.ids[0]) == none
	recreated := registry.update(lower('fn a() {}\nfn c() {}'))!
	assert recreated.ids[0] != before.ids[0]
	assert recreated.ids[1] == removed.ids[0]
}

fn test_identity_distinguishes_files_containers_and_receivers() {
	mut first := Registry.new(FileId(1))
	mut second := Registry.new(FileId(2))
	source := 'fn (a A) read() int {}\nfn (b B) read() int {}'
	old := first.update(lower(source))!
	other := second.update(lower(source))!
	assert old.ids[0] != other.ids[0]
	assert old.origin(other.ids[0]) == none
	changed := 'fn (renamed B) read() string {}\nfn (a A) read() int {}'
	current := first.update(lower(changed))!
	assert current.ids == [old.ids[1], old.ids[0]]
	assert old.surface.items[0].receiver != old.surface.items[1].receiver
}

fn test_identity_tracks_duplicate_occurrences_and_conditional_owners() {
	mut registry := Registry.new(FileId(0))
	source := '\$if linux { fn f() {} } \$else { fn f() {} }'
	before := registry.update(lower(source))!
	after := registry.update(lower('// 中\n' + source))!
	assert after.ids == before.ids
	assert before.ids[2] != before.ids[4]
	changed := registry.update(lower(source.replace('linux', 'windows')))!
	assert changed.ids[2] != before.ids[2]
	assert changed.ids[4] != before.ids[4]
	duplicates := registry.update(lower('fn f() {}\nfn f() {}'))!
	repeated := registry.update(lower('fn f() {}\nfn f() { return }'))!
	assert duplicates.ids == repeated.ids
}

fn test_identity_exhaustion_leaves_previous_state_untouched() {
	mut registry := Registry.new(FileId(0))
	existing := lower('fn f() {}')
	before := registry.update(existing)!
	registry.next = max_u64
	current := registry.update(existing)!
	assert current.ids == before.ids
	inserted := lower('fn g() {}\nfn h() {}')
	for limit in [max_u64, max_u64 - 1] {
		registry.next = limit
		registry.update(inserted) or {
			assert err.msg() == 'declaration identity space exhausted'
			assert voidptr(registry.previous) == voidptr(current)
			assert registry.next == limit
			continue
		}
		assert false
	}
}

fn test_member_insertions_preserve_existing_container_and_member_ids() {
	mut registry := Registry.new(FileId(0))
	before := registry.update(lower('struct S { x int }'))!
	after := registry.update(lower('struct S { y string\n x int }'))!
	assert before.ids[0] == after.ids[0]
	assert before.ids[1] == after.ids[1]
	assert before.ids[2] == after.ids[3]
	conditional := '\$if linux { fn a() {} }'
	old := registry.update(lower(conditional))!
	inserted := conditional.replace('fn a()', 'fn b() {}\nfn a()')
	new := registry.update(lower(inserted))!
	assert old.ids[0] == new.ids[0]
	assert old.ids[1] == new.ids[1]
	assert old.ids[2] == new.ids[3]
}

fn test_string_contents_and_embedded_function_types_are_significant() {
	pairs := {
		'const s = r"/* a */"': 'const s = r"/* b */"'
		'const s = "a\n b"':    'const s = "a b"'
		'struct S { X }':       'struct S { Y }'
		'fn f(x fn () int) {}': 'fn f(x fn () string) {}'
		'#flag linux -lm':      '#flag linux -lc'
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
	assert named[3].receiver.len > 0
	assert named[2].receiver.len == 0
	assert named[7].receiver.len == 0
}
