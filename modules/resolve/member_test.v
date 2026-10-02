module resolve

import modules.hir { Registry }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.vfs { FileId }

struct MemberCase {
	content  string
	library  string
	expected map[string]int
}

fn (c MemberCase) check() {
	parsed := Parse.file(Lexed.new(c.content)) or { panic(err) }
	assert parsed.diagnostics.len == 0, c.content
	dependency := Parse.file(Lexed.new(c.library)) or { panic(err) }
	assert dependency.diagnostics.len == 0, c.library
	mut app := Registry.new(FileId(1))
	mut lib := Registry.new(FileId(2))
	source := app.source(parsed.tree) or { panic(err) }
	library := lib.source(dependency.tree) or { panic(err) }
	inputs := [
		ModuleInput{'app', [source.index]},
		ModuleInput{'lib', [library.index]},
	]
	world := World.new(inputs) or { panic(err) }
	bound := world.bind_bodies(source) or { panic(err) }
	for query, target in c.expected {
		point := c.content.index(query) or { panic(query) }
		link := bound.definition_at(point) or {
			assert target < 0, query
			continue
		}
		assert link.source.start == point, query
		assert link.target.selection.start == target, query
	}
}

fn test_enum_paths_bind_each_nominal_segment_without_string_qualifiers() {
	library := 'pub enum Color { red\nblue }\nenum Hidden { red }'
	content := 'import lib as api\nimport lib { Color }\n' +
		'enum Local { red }\nfn f() { api.Color.red\nColor.blue\n' +
		'Local.red\napi.Hidden.red\napi.Color.missing\n' +
		'api.Color.red.next\nred\n.red\n}'
	expected := {
		'Color.red\n':    library.index('Color {')?
		'red\nColor':     library.index('red\n')?
		'blue\n':         library.index('blue }')?
		'red\napi':       content.index('red }')?
		'Hidden.red':     -1
		'red\napi.Color': -1
		'missing\n':      -1
		'red.next':       library.index('red\n')?
		'next\n':         -1
		'red\n.red':      -1
		'red\n}':         -1
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_enum_paths_stop_at_lexical_generic_and_module_shadowing() {
	library := 'pub enum Color { red }'
	content := 'import lib as api\nenum Color { red }\n' +
		'fn f[Color](api int) { Color.red\napi.Color.red\n' +
		'call(fn () { api.Color.red }) }\n' +
		'fn g() { Color := 1\nColor.red }'
	expected := {
		'red\napi':  -1
		'red\ncall': -1
		'red })':    -1
		'red }':     -1
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_construction_fields_obey_sections_and_layout_can_name_private_fields() {
	library := 'pub struct Record { hidden int\npub:\nvisible int\n' +
		'mut:\nsecret int\npub mut:\nwriteable int }'
	labels := [
		'hidden: value',
		'visible: value',
		'secret: value',
		'writeable: value',
	].join(', ')
	content := 'import lib as api\nfn f(value int) {\n' +
		'api.Record{${labels}}\n' +
		'__offsetof(api.Record, hidden)\n__offsetof(api.Record, secret)\n' +
		'__offsetof(api.Record, missing) }'
	expected := {
		'hidden:':    -1
		'visible:':   library.index('visible int')?
		'secret:':    -1
		'writeable:': library.index('writeable int')?
		'hidden)':    library.index('hidden int')?
		'secret)':    library.index('secret int')?
		'missing)':   -1
		'value,':     content.index('value int')?
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_constructor_labels_remain_separate_from_values_and_nested_types() {
	content := 'struct Inner { value int }\n' +
		'struct Outer { value Inner\nother int }\n' +
		'union Choice { value int\nother f64 }\n' +
		'fn f(value int) { Outer{value: Inner{value: value}, other: value}\n' +
		'Choice{value: value}\n__offsetof(Outer, other) }'
	expected := {
		'value: Inner': content.index('value Inner')?
		'value: value': content.index('value int }')?
		'value},':      content.index('value int)')?
		'other:':       content.index('other int')?
		'other)':       content.index('other int')?
	}
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_members_do_not_fall_back_through_aliases_or_generic_origins() {
	content := 'struct Record[T] { value int }\ntype Alias = Record[int]\n' +
		'fn f[Record]() { Record{value: 1}\n__offsetof(Record, value) }\n' +
		'fn g() { Alias{value: 1}\n__offsetof(Alias, value)\n' +
		'Record[int]{value: 1} }'
	expected := {
		'value: 1':    -1
		'value) }':    -1
		'value)\n':    -1
		'value: 1} }': content.index('value int')?
	}
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_generic_constructor_and_layout_fields_keep_type_arguments_visible() {
	library := 'pub struct Box[T] { pub: item T }'
	content := 'import lib as api\nfn f[T](value T) {\n' +
		'api.Box[T]{item: value}\n__offsetof(api.Box[T], item) }'
	expected := {
		'item:':  library.index('item T')?
		'item)':  library.index('item T')?
		'T]{':    content.index('[T]')? + 1
		'T],':    content.index('[T]')? + 1
		'value}': content.index('value T')?
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_ambiguous_and_conditional_members_remain_unresolved() {
	content := 'enum Color { red\nred }\nstruct Record {\n' +
		'value int\nvalue int\n$if linux { optional int } }\n' +
		'struct Generated[T] {\n' +
		'$for field in T.fields { fixed int }\nknown int }\n' +
		'fn f() { Color.red\nRecord{value: 1, optional: 2}\n' +
		'__offsetof(Record, value)\nGenerated{known: 1} }'
	expected := {
		'red\nRecord': -1
		'value:':      -1
		'optional:':   -1
		'value)':      -1
		'known:':      -1
	}
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_long_paths_do_not_use_recursive_resolution_or_repeated_prefix_scans() {
	content := 'enum Color { red }\nfn f() { Color.red' +
		'.next'.repeat(10000) + '\ncall().field' + '.next'.repeat(10000) + ' }'
	expected := {
		'red.next': content.index('red }')?
		'next':     -1
		'field':    -1
	}
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_generic_origins_and_local_types_are_not_nominal_receivers() {
	content := 'struct Box[T] { value int\n' +
		'default int = __offsetof(T, value) }\nfn f() {\n' +
		'enum Local { red }\nstruct Inner { value int }\n' +
		'Local.red\nInner{value: 1}\n__offsetof(Inner, value)\n}'
	expected := {
		'value) }\n': -1
		'red\nInner': -1
		'value:':     -1
		'value)\n}':  -1
	}
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_unknown_generated_module_names_block_import_alias_fallback() {
	library := 'pub enum Color { red }'
	content := 'import lib as api\n' +
		'$for field in T.fields { const generated = 1 }\n' +
		'fn f() { api.Color.red }'
	expected := {
		'Color.red': -1
		'red }':     -1
	}
	case := MemberCase{content, library, expected}
	case.check()
}
