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

fn test_parameter_and_method_receivers_bind_direct_nominal_fields() {
	library := 'pub struct Record[T] { hidden int\npub:\nvalue T }'
	content := 'import lib as api\nstruct Local { hidden int }\n' +
		'fn (self Local) f[T](first &api.Record[T], second api.Record[T]) {\n' +
		'self.hidden\nfirst.value\nsecond.value\nfirst.hidden\n' +
		'api.Record.value\nlast()\nfirst.missing }'
	expected := {
		'hidden\nfirst': content.index('hidden int')?
		'value\nsecond': library.index('value T')?
		'value\nfirst':  library.index('value T')?
		'hidden\napi':   -1
		'value\nlast':   -1
		'missing }':     -1
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_constructor_local_types_are_bound_before_nested_initializers() {
	content := 'struct Inner { value int }\nstruct Outer { item Inner }\n' +
		'fn f() { outer := Outer{item: Inner{value: 1}}\nouter.item\n' +
		'inner := Inner{value: if true { nested := Inner{}\n' +
		'nested.value } else { 0 }}\ninner.value\n' +
		'inner.value.unknown\ninner.missing\n' +
		'{ inner := 1\ninner.value }\ninner.value\n}'
	expected := {
		'item\n':         content.index('item Inner')?
		'value } else':   content.index('value int')?
		'value\ninner.v': content.index('value int')?
		'value.unknown':  content.index('value int')?
		'unknown\n':      -1
		'missing\n':      -1
		'value }\n':      -1
		'value\n}':       content.index('value int')?
	}
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_explicit_nested_captures_preserve_parameter_and_constructor_types() {
	content := 'struct Record { value int }\nfn f(input Record) {\n' +
		'local := Record{}\na := fn [input, local] () {\n' +
		'input.value\nlocal.value\nb := fn [input] () {\n' +
		'input.value\nfirst() } }\n' +
		'c := fn () { input.value\nsecond() }\n' +
		'd := fn [absent] () { absent.value\nthird() }\n' +
		'e := fn [input] (input int) { input.value\nfourth() }\n' +
		'g := fn (own Record) { own.value\nfifth() } }'
	expected := {
		'value\nlocal':  content.index('value int')?
		'value\nb':      content.index('value int')?
		'value\nfirst':  content.index('value int')?
		'value\nsecond': -1
		'value\nthird':  -1
		'value\nfourth': -1
		'value\nfifth':  content.index('value int')?
	}
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_unknown_value_types_never_become_type_names_or_import_aliases() {
	content := 'struct Record { value int }\nenum Color { red }\n' +
		'type Alias = Record\nfn f[Record](generic Record, alias Alias,\n' +
		'array []Alias, optional ?Alias, color Color) {\n' +
		'generic.value\nalias.value\narray.value\noptional.value\n' +
		'color.red\nRecord{value: 1}\n}\n' +
		'fn g() { value := call()\nvalue.value\n' +
		'a, b := Record{}\na.value\nb.value\n' +
		'copy := Record{}\nnext := copy\nnext.value\n' +
		'__offsetof(copy, value)\ncopy{value: 1} }'
	expected := {
		'value\nalias':    -1
		'value\narray':    -1
		'value\noptional': -1
		'value\ncolor':    -1
		'red\n':           -1
		'value: 1':        -1
		'value\na,':       -1
		'value\nb':        -1
		'value\ncopy':     -1
		'value\n__':       -1
		'value)':          -1
	}
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_signature_recovery_preserves_types_and_generic_shadowing() {
	library := 'pub struct Record { pub: value int }'
	content := 'import lib as api\nfn f(api int, left, right api.Record) {\n' +
		'left.value\nright.value\n' +
		'cb := fn [] [Record](input Record) { input.value }\n' +
		'other := fn (input api.Record) { input.value } }'
	expected := {
		'value\nright': library.index('value int')?
		'value\ncb':    library.index('value int')?
		'value }\n':    -1
		'value } }':    -1
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_nominal_parameter_fields_remain_uncertain_with_ambiguous_owners() {
	content := 'struct Record { value int }\nstruct Record { value int }\n' +
		'fn f(input Record) { input.value }\n' +
		'fn g(input Missing) { input.value }\n' +
		'fn h(input int) { input.value }'
	expected := {
		'value }\nfn g': -1
		'value }\nfn h': -1
		'value }':       -1
	}
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_deep_captures_share_the_original_nominal_without_recursive_typing() {
	content := 'struct Record { value int }\nfn f(input Record) {\n' +
		'call(fn [input] () {'.repeat(2000) +
		'input.value' + '})'.repeat(2000) + '}'
	expected := {
		'value}': content.index('value int')?
	}
	case := MemberCase{content, '', expected}
	case.check()
}
