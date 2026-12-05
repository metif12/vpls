module resolve

import modules.project { Module }
import modules.hir { Registry }
import modules.parser { EntryPoint }
import modules.vfs { FileId }
import strings

struct MemberCase {
	content  string
	library  string
	expected map[string]int
}

fn (c MemberCase) check() {
	parsed := EntryPoint.file.source(c.content) or { panic(err) }
	assert parsed.diagnostics.len == 0, c.content
	dependency := EntryPoint.file.source(c.library) or { panic(err) }
	assert dependency.diagnostics.len == 0, c.library
	mut app := Registry{ file: FileId(1) }
	mut lib := Registry{ file: FileId(2) }
	source := app.source(parsed.tree) or { panic(err) }
	library := lib.source(dependency.tree) or { panic(err) }
	inputs := [
		Module[&hir.Index]{'app', [source.index]},
		Module[&hir.Index]{'lib', [library.index]},
	]
	world := World.new(inputs, none) or { panic(err) }
	bound := world.bind_source(source) or { panic(err) }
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
		'fn g() { Color := 1\nColor.red\n}'
	expected := {
		'red\napi':  -1
		'red\ncall': -1
		'red })':    -1
		'red\n}':    -1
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
		'struct Defaults { Inner = Inner{value: 4} }\n' +
		'union Choice { value int\nother f64 }\n' +
		'fn f(value int) { Outer{value: Inner{value: value}, other: value}\n' +
		'Choice{value: value}\n__offsetof(Outer, other) }'
	expected := {
		'value: 4':     content.index('value int }')?
		'value: Inner': content.index('value Inner')?
		'value: value': content.index('value int }')?
		'value},':      content.index('value int)')?
		'other:':       content.index('other int')?
		'other)':       content.index('other int')?
	}
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_concrete_alias_fields_resolve_and_shadowed_types_stay_unknown() {
	content := 'struct Record[T] { value int }\ntype Alias = Record[int]\n' +
		'fn f[Record]() { Record{value: 1}\n__offsetof(Record, value) }\n' +
		'fn g() { Alias{value: 2}\n__offsetof(Alias, value)\n' +
		'Record[int]{value: 1} }'
	field := content.index('value int')?
	expected := {
		'value: 1':    -1
		'value) }':    -1
		'value)\n':    field
		'value: 2':    field
		'value: 1} }': field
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

fn test_incomplete_embedding_prevents_an_unproven_field_definition() {
	for fields in ['Known\nGenerated', 'Generated\nKnown'] {
		content := 'struct Known { value int }\n' +
			'struct Generated { $for field in T.fields { fixed int } }\n' +
			'struct Both { ${fields} }\nfn f(b Both) { _ = b.value }'
		expected := {
			'value }': -1
		}
		case := MemberCase{content, '', expected}
		case.check()
	}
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
		'value\narray':    content.index('value int')?
		'value\noptional': -1
		'value\ncolor':    -1
		'red\n':           -1
		'value: 1':        -1
		'value\na,':       -1
		'value\nb':        -1
		'value\ncopy':     -1
		'value\n__':       content.index('value int')?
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
	expected := { 'value}': content.index('value int')? }
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_copy_reference_and_grouped_values_share_nominal_origins() {
	content := 'struct Row { value int }\nfn f(input Row) {\n' +
		'copy := input\ncopy.value\n' +
		'pointer := &(Row{value: 1})\npointer.value\n' +
		'grouped := (((copy)))\ngrouped.value\n' +
		'captured := fn [grouped] () { grouped.value }\n' +
		'namespace := Row\nnamespace.value\n' +
		'unsupported := -copy\nunsupported.value\n}'
	target := content.index('value int')?
	expected := {
		'value\npointer':     target
		'value\ngrouped':     target
		'value\ncaptured':    target
		'value }\n':          target
		'value\nunsupported': -1
		'value\n}':           -1
	}
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_field_types_resolve_in_the_declaring_module_and_stop_at_unknowns() {
	library := 'struct Leaf { pub: value int }\n' +
		'pub struct Tree[T] { pub:\nleaf &Leaf\nitems []Leaf\n' +
		'unknown T\noptional ?Leaf\nnext &Tree[T] }'
	content := 'import lib as api\nstruct Leaf { value string }\n' +
		'fn f(root api.Tree[int]) { root.leaf.value\n' +
		'root.next.next.leaf.value\ncopy := root.leaf\ncopy.value\n' +
		'root.items.value\nroot.unknown.value\nroot.optional.value\n}'
	target := library.index('value int')?
	expected := {
		'value\nroot.next':     target
		'value\ncopy':          target
		'value\nroot.items':    target
		'value\nroot.unknown':  -1
		'value\nroot.optional': -1
		'value\n}':             -1
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_function_results_use_explicit_signatures_without_entering_bodies() {
	library := 'struct Row { pub: value int }\n' +
		'pub fn make() &Row { return make() }\n' +
		'pub fn generic[T]() Row { return Row{} }\n' +
		'pub fn unknown[T]() T { return T{} }\n' +
		'pub fn optional() ?Row { return none }\n' +
		'pub fn multiple() (Row, Row) { return Row{}, Row{} }'
	content := 'import lib as api\nfn f() {\n' +
		'row := api.make()\nrow.value\napi.make().value\n' +
		'api.generic[int]().value\napi.unknown[int]().value\n' +
		'api.optional().value\napi.multiple().value\n' +
		'api.make.value\napi.make()().value\n' +
		'function := api.make\nfunction.value\n}'
	target := library.index('value int')?
	expected := {
		'value\napi.make()':     target
		'value\napi.generic':    target
		'value\napi.unknown':    target
		'value\napi.optional':   -1
		'value\napi.multiple':   -1
		'value\napi.make.value': -1
		'value\napi.make()()':   -1
		'value\nfunction':       -1
		'value\n}':              -1
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_composite_receivers_preserve_values_and_reject_index_type_guesses() {
	content := 'struct Row { value int }\nfn make() Row { return Row{} }\n' +
		'fn f(input Row, index int) { (input).value\n' +
		'(&(Row{})).value\n((make())).value\n' +
		'copy := (make()).value\ncopy.value\n' +
		'input[index].value\n(make())[index].value\n' +
		'(input + input).value\n}'
	target := content.index('value int')?
	expected := {
		'value\n(&':         target
		'value\n((':         target
		'value\ncopy :=':    target
		'value\ncopy.value': target
		'value\ninput':      -1
		'value\n(make':      -1
		'value\n(input':     -1
		'value\n}':          -1
	}
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_long_nominal_field_chains_do_not_expand_recursive_types() {
	content := 'struct Node { next &Node\nvalue int }\n' +
		'fn make() Node { return Node{} }\n' +
		'fn f() { make()' + '.next'.repeat(10000) + '.value }'
	expected := { 'value }': content.index('value int')? }
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_qualified_field_and_return_types_use_their_own_import_environment() {
	app := 'import lib as api\nstruct Leaf { value string }\n' +
		'fn f(input api.Holder) { input.leaf.value\napi.make().value }'
	library := 'import dep as model\n' +
		'pub struct Holder { pub: leaf model.Leaf }\n' +
		'pub fn make() model.Leaf { return model.Leaf{} }'
	dependency := 'pub struct Leaf { pub: value int }'
	contents := {
		'app': app
		'lib': library
		'dep': dependency
	}
	paths := ['app', 'lib', 'dep']
	mut inputs := []Module[&hir.Index]{}
	mut client := ?hir.Region(none)
	for slot, path in paths {
		parsed := EntryPoint.file.source(contents[path])!
		assert parsed.diagnostics.len == 0
		mut registry := Registry{ file: FileId(slot + 1) }
		source := registry.source(parsed.tree)!
		inputs << Module[&hir.Index]{path, [source.index]}
		if path == 'app' {
			client = source
		}
	}
	world := World.new(inputs, none)!
	bound := world.bind_source(client?)!
	queries := ['value\napi', 'value }']
	for query in queries {
		link := bound.definition_at(app.index(query)?)?
		assert link.target.symbol.owner.file == FileId(3)
		assert link.target.selection.start == dependency.index('value int')?
	}
}

fn test_shaped_parameters_project_only_valid_members() {
	library := 'pub struct Row { pub: value int }'
	forms := {
		'pointer.value':                     true
		'(*pointer).value':                  true
		'(*(*double)).value':                true
		'(*row).value':                      false
		'(&rows)[0][0].value':               false
		'([]api.Row{len: 1})[0].value':      true
		'([3]api.Row{})[0].value':           true
		"(map[string]api.Row{})['k'].value": true
		'rows[0].value':                     true
		'fixed[0].value':                    true
		"mapped['k'].value":                 true
		"nested[0]['k'][0].value":           true
		'(&rows)[0].value':                  true
		'pointer[0].value':                  true
		'pointer[0]!.value':                 true
		'rows.value':                        false
		'fixed.value':                       false
		'mapped.value':                      false
		'optional.value':                    false
		'optional?.value':                   true
		'optional!.value':                   false
		'optional or { row }.value':         true
		'optional or { row } or {}.value':   false
		'row?.value':                        false
		'row!.value':                        false
		'row[0].value':                      false
		'rows[0]!.value':                    true
		'rows[0]?.value':                    false
		'rows[0] or { row }.value':          true
		"mapped['k']!.value":                true
		"mapped['k']?.value":                false
		'rows[0..1].value':                  false
		'rows[0, 1].value':                  false
		'unknown[0].value':                  false
	}
	header := 'import lib as api\nfn f[T](row api.Row, pointer &api.Row, ' +
		'double &&api.Row, rows []api.Row, fixed [3]api.Row, ' +
		'mapped map[string]api.Row, nested []map[string][3]api.Row, ' +
		'optional ?api.Row, unknown []T) {\n'
	for form, valid in forms {
		content := header + form + '\n}'
		target := if valid { library.index('value int')? } else { -1 }
		expected := { 'value\n}': target }
		case := MemberCase{content, library, expected}
		case.check()
	}
}

fn test_declared_field_and_call_shapes_compose_without_unwrapping_early() {
	library := 'pub struct Row { pub: value int }\n' +
		'pub struct Batch { pub: rows []Row\nfixed [3]&Row\n' +
		'mapped map[string]Row\noptional ?Row }\n' +
		'pub fn rows() []Row {}\npub fn fixed() [3]Row {}\n' +
		'pub fn mapped() map[string]Row {}\n' +
		'pub fn maybe() ?Batch {}\npub fn fetch() !Batch {}\n' +
		'pub fn unknown[T]() []T {}\n'
	forms := {
		'batch.rows[0].value':                    true
		'(*batch.fixed[0]).value':                true
		"batch.mapped['k'].value":                true
		'batch.optional?.value':                  true
		'api.rows()[0].value':                    true
		'api.fixed()[0].value':                   true
		"api.mapped()['k'].value":                true
		'api.maybe()?.rows[0].value':             true
		'api.fetch()!.rows[0].value':             true
		'api.fetch() or { batch }.value':         false
		'api.fetch() or { batch }.rows[0].value': true
		'api.maybe().rows[0].value':              false
		'api.fetch().rows[0].value':              false
		'api.maybe()!.rows[0].value':             false
		'api.fetch()?.rows[0].value':             false
		'api.unknown[int]()[0].value':            false
		'api.rows[0].value':                      false
	}
	for form, valid in forms {
		content := 'import lib as api\nfn f(batch api.Batch) {\n' + form + '\n}'
		target := if valid { library.index('value int')? } else { -1 }
		expected := { 'value\n}': target }
		case := MemberCase{content, library, expected}
		case.check()
	}
}

fn test_unwrapped_copies_guards_and_captures_keep_lexical_boundaries() {
	library := 'pub struct Row { pub: value int }\n' +
		'pub fn maybe() ?Row {}\npub fn fetch() !Row {}\n'
	content := 'import lib as api\nfn f(rows []api.Row, index int) {\n' +
		'copy := rows[index]\nfn [copy] () { copy.value }\n' +
		'if found := api.maybe() { found.value\n' +
		'fn [found] () { found.value } } else { found.value }\n' +
		'if item := api.fetch() { item.value }\n' +
		'if item := rows[index] { item.value }\n' +
		'fallback := api.fetch() or { err\nreturn }\nfallback.value\n' +
		'if bad := copy { bad.value }\nerr\n}'
	field := library.index('value int')?
	expected := {
		'index]':                   content.index('index int')?
		'value }\nif':              field
		'value\nfn':                field
		'value } } else':           field
		'value }\nif item':         -1
		'value }\nif item := rows': field
		'value }\nfallback':        field
		'value\nif bad':            field
		'value }\nerr':             -1
		'err\n}':                   -1
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_deep_type_layers_and_recursive_element_members_are_iterative() {
	library := 'pub struct Row { pub: children []Row\nvalue int }'
	depth := 10000
	typ := '[]'.repeat(depth) + 'api.Row'
	expression := 'rows' + '[0]'.repeat(depth) + '.value'
	content := 'import lib as api\nfn f(rows ${typ}) { ${expression} }'
	expected := { 'value }': library.index('value int')? }
	case := MemberCase{content, library, expected}
	case.check()
	chain := 'row' + '.children[0]'.repeat(depth) + '.value'
	recursive := 'import lib as api\nfn f(row api.Row) { ${chain} }'
	chained := MemberCase{recursive, library, expected}
	chained.check()
}

fn test_checked_indices_do_not_unwrap_optional_elements_twice() {
	library := 'pub struct Row { pub: value int }'
	forms := {
		'rows[0]!.value':                false
		'rows[0] or { none }.value':     false
		'rows[0] or { none }?.value':    true
		"mapped['k']!?.value":           true
		"mapped['k'] or { none }.value": false
		'rows[0]?.value':                false
	}
	header := 'import lib as api\n' +
		'fn f(rows []?api.Row, mapped map[string]?api.Row) { '
	resolved := { 'value }': library.index('value int')? }
	unresolved := { 'value }': -1 }
	for form, valid in forms {
		content := header + form + ' }'
		expected := if valid { resolved } else { unresolved }
		case := MemberCase{content, library, expected}
		case.check()
	}
}

fn test_instance_static_and_interface_members_keep_distinct_access_modes() {
	library := 'pub struct Row { pub: number int }\n' +
		'pub struct Store { pub: field Row }\n' +
		'pub interface Reader { field Row\nread() Row }\n' +
		'pub fn (s Store) read() Row {}\n' +
		'pub fn (s &Store) pointer() Row {}\n' +
		'pub fn (mut s Store) update() Row {}\n' +
		'fn (s Store) hidden() Row {}\n' +
		'pub fn Store.make() Store {}'
	forms := {
		'store.read().number':            true
		'store.pointer().number':         true
		'store.update().number':          true
		'(&store).read().number':         true
		'api.Store.make().read().number': true
		'reader.field.number':            true
		'reader.read().number':           true
		'rows[0].read().number':          true
		'store.hidden().number':          false
		'api.Store.read().number':        false
		'store.make().read().number':     false
		'api.Reader.read().number':       false
		'api.Reader{}.field.number':      false
		'rows.read().number':             false
	}
	header := 'import lib as api\n' +
		'fn f(store api.Store, reader api.Reader, rows []api.Store) {\n'
	for form, valid in forms {
		content := header + form + '\n}'
		target := if valid { library.index('number int')? } else { -1 }
		expected := { 'number\n}': target }
		case := MemberCase{content, library, expected}
		case.check()
	}
}

fn test_method_calls_and_reads_resolve_field_collisions_by_context() {
	library := 'pub struct Row { pub: number int }\n' +
		'pub struct Store { pub: read Row }\n' +
		'pub fn (s Store) read() Row {}\n' +
		'pub fn (s Store) generic[T]() Row {}'
	content := 'import lib as api\nfn f(store api.Store) {\n' +
		'store.read.number\nstore.read().number\n' +
		'cb := store.read\ncb().number\nstore.generic[int]().number }'
	expected := {
		'read.number':           library.index('read Row')?
		'read().':               library.index('read() Row')?
		'number\ncb':            library.index('number int')?
		'number\nstore.generic': -1
		'generic[int]':          library.index('generic[T]')?
		'number }':              library.index('number int')?
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_callable_copies_and_captures_keep_return_types() {
	library := 'pub struct Row { pub: number int }\n' +
		'pub struct Store {}\npub fn (s Store) read() ![]Row {}\n' +
		'pub fn make() ?Row {}\npub fn Store.new() Store {}'
	forms := {
		'call := api.make\ncall()?.number':                       true
		'call := store.read\ncall()![0].number':                  true
		'call := store.read\ncopy := call\ncopy()![0].number':    true
		'call := store.read\nfn [call] () { call()![0].number }': true
		'call := store.read\nfn () { call()![0].number }':        false
		'call := api.Store.new\ncall().read()![0].number':        true
		'call := api.Store\ncall().read()![0].number':            false
	}
	for form, valid in forms {
		content := 'import lib as api\nfn f(store api.Store) {\n' + form + '\n}'
		query := if form.ends_with('}') { 'number }' } else { 'number\n}' }
		target := if valid { library.index('number int')? } else { -1 }
		expected := { query: target }
		case := MemberCase{content, library, expected}
		case.check()
	}
}

fn test_method_resolution_filters_conditional_ambiguous_and_specialized_receivers() {
	library := 'pub struct Row { pub: number int }\n' +
		'pub struct Store {}\npub struct Box[T] {}\n' +
		'pub fn (s Store) read() Row {}\n' +
		'pub fn (s Store) read() Row {}\n' +
		'@[if debug]\npub fn (s Store) gated() Row {}\n' +
		'pub fn (s Box[int]) specialized() Row {}\n' +
		'pub fn (s Box[[]T]) generic() Row {}\n' +
		'pub fn (s []Store) container() Row {}'
	forms := [
		'store.read()',
		'store.gated()',
		'box.specialized()',
		'box.generic()',
		'store.container()',
	]
	for form in forms {
		content := 'import lib as api\n' +
			'fn f(store api.Store, box api.Box[string]) { ' +
			form + '.number }'
		expected := { 'number }': -1 }
		case := MemberCase{content, library, expected}
		case.check()
	}
}

fn test_methods_across_files_use_the_declaration_import_context() {
	types := 'pub struct Row { pub: number int }'
	data := 'pub struct Store {}'
	methods := 'import lib as model\n' +
		'pub fn (s Store) read() model.Row {}\n' +
		'pub fn Store.make() Store {}'
	content := 'import app as api\nstruct Row { number bool }\n' +
		'fn f() { api.Store.make().read().number }'
	mut sources := []hir.Region{}
	for slot, text in [types, data, methods, content] {
		parsed := EntryPoint.file.source(text)!
		assert parsed.diagnostics.len == 0
		mut registry := Registry{ file: FileId(slot + 1) }
		sources << registry.source(parsed.tree)!
	}
	inputs := [
		Module[&hir.Index]{'lib', [sources[0].index]},
		Module[&hir.Index]{'app', [sources[1].index, sources[2].index]},
		Module[&hir.Index]{'client', [sources[3].index]},
	]
	world := World.new(inputs, none)!
	bound := world.bind_source(sources[3])!
	link := bound.definition_at(content.index('number }')?)?
	assert link.target.symbol.owner.file == FileId(1)
	assert link.target.selection.start == types.index('number int')?
	method := bound.definition_at(content.index('read().')?)?
	assert method.target.symbol.owner.file == FileId(3)
	assert method.target.selection.start == methods.index('read()')?
}

fn test_deep_method_result_chains_do_not_expand_bodies_or_recurse() {
	library := 'pub struct Row { pub: number int }\n' +
		'pub fn (r Row) next() Row { return r.next() }'
	expression := 'row' + '.next()'.repeat(10000) + '.number'
	content := 'import lib as api\nfn f(row api.Row) { ' + expression + ' }'
	expected := { 'number }': library.index('number int')? }
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_member_visibility_and_conditional_priorities_do_not_fall_through() {
	library := 'pub struct Row { pub: number int }\n' +
		'pub struct Store { hidden Row\npub: gated Row }\n' +
		'pub fn (s Store) hidden() Row {}\n' +
		'@[if debug]\npub fn (s Store) gated() Row {}'
	content := 'import lib as api\nfn f(store api.Store) {\n' +
		'store.hidden.number\nstore.hidden().number\n' +
		'store.gated.number\nstore.gated().number }'
	expected := {
		'hidden.number': -1
		'hidden().':     library.index('hidden() Row')?
		'gated.number':  library.index('gated Row')?
		'gated().':      -1
		'number }':      -1
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_aggregate_aliases_preserve_names_and_inherit_field_types() {
	library := 'pub struct Leaf { pub: number int }\n' +
		'pub struct Row { hidden int\npub: child Leaf }\n' +
		'pub type Alias = Row\npub type Chain = Alias\n' +
		'pub fn make() Chain {}\npub union Choice { pub: member Leaf }\n' +
		'pub type Selected = Choice'
	content := 'import lib as api\nfn f(x api.Chain, u api.Selected) {\n' +
		'api.Chain{child: api.Leaf{}}\nx.child.number\n' +
		'copy := x\nfn [copy] () { copy.child.number }\n' +
		'api.make().child.number\nx.hidden\n' +
		'__offsetof(api.Chain, hidden)\n' +
		'api.Selected{member: api.Leaf{}}\nu.member.number\n}'
	expected := {
		'Chain{':        library.index('Chain =')?
		'child:':        library.index('child Leaf')?
		'child.number':  library.index('child Leaf')?
		'number\n':      library.index('number int')?
		'number }':      library.index('number int')?
		'number\nx':     library.index('number int')?
		'hidden\n':      -1
		'hidden)':       library.index('hidden int')?
		'member:':       library.index('member Leaf')?
		'member.number': library.index('member Leaf')?
		'number\n}':     library.index('number int')?
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_enum_and_interface_aliases_keep_distinct_member_modes() {
	library := 'pub enum Color { red }\npub type Paint = Color\n' +
		'pub struct Row { pub: number int }\n' +
		'pub interface Reader { item Row\nread() Row }\n' +
		'pub type Source = Reader\npub type Service = Source'
	content := 'import lib as api\nfn f(s api.Service, c api.Paint) {\n' +
		'api.Paint.red\nc.red\ns.item.number\ns.read().number\n' +
		'cb := s.read\ncb().number\n' +
		'api.Paint{red: 1}\napi.Service{item: api.Row{}}\n' +
		'api.Service{}.item\n__offsetof(api.Service, item) }'
	expected := {
		'red\nc':      library.index('red }')?
		'red\ns':      -1
		'item.number': library.index('item Row')?
		'read().':     library.index('read() Row')?
		'number\ns':   library.index('number int')?
		'number\ncb':  library.index('number int')?
		'number\napi': library.index('number int')?
		'red:':        -1
		'item:':       -1
		'item\n':      -1
		'item)':       -1
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_alias_shapes_project_across_type_boundaries_without_flattening() {
	library := 'pub struct Row { pub: number int }\n' +
		'pub type Alias = Row\npub type Ref = &Alias\n' +
		'pub type Rows = []Alias\npub type Fixed = [3]Ref\n' +
		'pub type Table = map[string]Rows\npub type Maybe = ?Table\n' +
		'pub type Matrix = []Rows\npub fn load() !Table {}'
	content := 'import lib as api\n' +
		'fn f(r api.Ref, a api.Rows, f api.Fixed, t api.Table,\n' +
		'm api.Maybe, p &api.Rows, nested api.Matrix) {\n' +
		'r.number\n(*r).number\na[0].number\nf[0].number\n' +
		"t['k'][0].number\nm?['k'][0].number\np[0].number\n" +
		'nested[0][0].number\n' +
		"api.load()!['k'][0].number\n" +
		'a.number\na[0][0].number\nm.number\nm!.number\n}'
	valid := [
		'number\n(*',
		'number\na[',
		'number\nf[',
		'number\nt[',
		'number\nm?',
		'number\np[',
		'number\nnested',
		'number\napi.',
		'number\na.number',
	]
	mut expected := map[string]int{}
	for query in valid {
		expected[query] = library.index('number int')?
	}
	invalid := [
		'number\na[0][',
		'number\nm.number',
		'number\nm!',
		'number\n}',
	]
	for query in invalid {
		expected[query] = -1
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_alias_methods_override_inherit_and_keep_bound_return_types() {
	library := 'pub struct Row { pub: number int }\n' +
		'pub fn (r Row) base() Row {}\npub fn Row.make() Row {}\n' +
		'pub fn (r Row) choose() Row {}\n' +
		'pub type Alias = Row\npub type Chain = Alias\n' +
		'pub fn (r Alias) choose() Alias {}\n' +
		'pub fn (r Alias) number() Alias {}\n' +
		'pub fn Alias.create() Chain {}\n' +
		'pub type Rows = []Chain\npub fn (r Rows) first() Chain {}'
	content := 'import lib as api\nfn f(x api.Chain, rows api.Rows) {\n' +
		'x.choose().number\nx.base().number\nx.number\nx.number().number\n' +
		'api.Chain.make().number\napi.Chain.create().number\n' +
		'rows.first().number\nrows[0].choose().number\n' +
		'cb := x.choose\nfn [cb] () { cb().number }\n' +
		'ptr := &x\nptr[0].choose().number\n' +
		'api.Chain.choose()\nx.create()\n}'
	expected := {
		'choose().number\nx.base': library.index('choose() Alias')?
		'base().':                 library.index('base() Row')?
		'number\nx.number()':      library.index('number int')?
		'number().':               library.index('number() Alias')?
		'make().':                 library.index('make() Row')?
		'create().':               library.index('create() Chain')?
		'first().':                library.index('first() Chain')?
		'choose().number\ncb':     library.index('choose() Alias')?
		'choose\nfn':              library.index('choose() Alias')?
		'number }':                library.index('number int')?
		'choose().number\napi':    library.index('choose() Alias')?
		'choose()\nx':             -1
		'create()\n':              -1
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_invalid_alias_graphs_and_preferred_methods_block_fallback() {
	library := 'pub struct Row { pub: number int }\n' +
		'pub fn (r Row) read() Row {}\npub type Alias = Row\n' +
		'fn (a Alias) read() Row {}\npub type Loop = Other\n' +
		'pub type Other = []Loop\npub type Missing = Absent\n' +
		'pub type Failure = !Row\npub type Generic[T] = Row\n' +
		'pub struct Box[T] { pub: number int }\n' +
		'pub type Applied = Box[int]\npub type Choice = Row | Box[int]'
	content := 'import lib as api\n' +
		'fn f(a api.Alias, loop api.Loop, missing api.Missing,\n' +
		'failed api.Failure, generic api.Generic[int],\n' +
		'applied api.Applied, choice api.Choice) {\n' +
		'a.read().number\nloop[0].number\nmissing.number\n' +
		'failed!.number\ngeneric.number\napplied.number\nchoice.number\n}'
	queries := [
		'read().',
		'number\nloop',
		'number\nmissing',
		'number\nfailed',
		'number\ngeneric',
		'number\napplied',
		'number\n}',
	]
	mut expected := map[string]int{}
	for query in queries {
		expected[query] = -1
	}
	expected['number\nchoice'] = library.last_index('number int')?
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_long_alias_chains_and_cycles_use_an_iterative_graph() {
	mut source := strings.new_builder(300000)
	source.write_string('struct Row { number int }\ntype Alias0 = Row\n')
	for i in 1 .. 10000 {
		source.write_string('type Alias${i} = Alias${i - 1}\n')
	}
	source.write_string('fn f(x Alias9999) { x.number }')
	content := source.str()
	expected := { 'number }': content.index('number int')? }
	case := MemberCase{content, '', expected}
	case.check()
	cyclic := content.replace('Alias0 = Row', 'Alias0 = Alias9999')
	missing := { 'number }': -1 }
	blocked := MemberCase{cyclic, '', missing}
	blocked.check()
}

fn test_aliases_and_methods_use_their_own_file_imports() {
	types := 'pub struct Row { pub: number int }\n' +
		'pub fn (r Row) inherited() Row {}'
	aliases := 'import lib as model\npub type Alias = model.Row'
	methods := 'import lib as result\n' +
		'pub fn (a Alias) own() result.Row {}'
	content := 'import app as api\nstruct Row { number bool }\n' +
		'fn f(a api.Alias) { a.number\na.inherited().number\na.own().number }'
	mut sources := []hir.Region{}
	for slot, text in [types, aliases, methods, content] {
		parsed := EntryPoint.file.source(text)!
		assert parsed.diagnostics.len == 0
		mut registry := Registry{ file: FileId(slot + 1) }
		sources << registry.source(parsed.tree)!
	}
	inputs := [
		Module[&hir.Index]{'lib', [sources[0].index]},
		Module[&hir.Index]{'app', [sources[1].index, sources[2].index]},
		Module[&hir.Index]{'client', [sources[3].index]},
	]
	world := World.new(inputs, none)!
	bound := world.bind_source(sources[3])!
	for query in ['number\n', 'number }'] {
		link := bound.definition_at(content.index(query)?)?
		assert link.target.symbol.owner.file == FileId(1)
		assert link.target.selection.start == types.index('number int')?
	}
	inherited := bound.definition_at(content.index('inherited().')?)?
	assert inherited.target.symbol.owner.file == FileId(1)
	own := bound.definition_at(content.index('own().')?)?
	assert own.target.symbol.owner.file == FileId(3)
}

fn test_alias_method_priority_blocks_ambiguous_and_conditional_fallback() {
	library := 'pub struct Row { pub: number int }\n' +
		'pub fn (r Row) read() Row {}\npub fn Row.make() Row {}\n' +
		'pub type Gated = Row\npub type Duplicate = Row\n' +
		'pub type Alias = Row\n' +
		'@[if debug]\npub fn (a Gated) read() Row {}\n' +
		'pub fn (a Duplicate) read() Row {}\n' +
		'pub fn (a Duplicate) read() Row {}\n' +
		'pub fn Alias.make() Alias {}'
	content := 'import lib as api\n' +
		'fn f(g api.Gated, d api.Duplicate) {\n' +
		'g.read().number\nd.read().number\napi.Alias.make().number }'
	expected := {
		'read().number\nd':   -1
		'number\nd':          -1
		'read().number\napi': -1
		'number\napi':        -1
		'make().':            library.index('make() Alias')?
		'number }':           library.index('number int')?
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_embedded_fields_keep_declaration_identity_and_propagate_types() {
	library := 'pub struct Leaf { hidden int\npub: number int }\n' +
		'pub struct Mid { Leaf }\npub struct Outer { &Mid }\n' +
		'pub type Alias = Outer'
	content := 'import lib as api\nfn f(x api.Alias) {\n' +
		'x.Mid.Leaf.number\nx.Leaf.number\nx.number\n' +
		'copy := x.Mid\nfn [copy] () { copy.number }\n' +
		'api.Outer{number: 1}\napi.Outer{Mid: &api.Mid{}}\n' +
		'__offsetof(api.Outer, Mid)\n__offsetof(api.Outer, number)\n' +
		'x.hidden\nx.Leaf.hidden\napi.Outer.number\n}'
	expected := {
		'Mid.Leaf':       library.index('Mid }')?
		'Leaf.number':    library.index('Leaf }')?
		'number\nx.Leaf': library.index('number int')?
		'number\ncopy':   library.index('number int')?
		'number }':       library.index('number int')?
		'number:':        library.index('number int')?
		'Mid:':           library.index('Mid }')?
		'Mid)':           library.index('Mid }')?
		'number)':        -1
		'hidden\nx':      -1
		'hidden\napi':    -1
		'number\n}':      -1
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_embedding_merges_diamonds_and_rejects_distinct_origins_at_any_depth() {
	content := 'struct Leaf { number int }\nstruct Left { Leaf }\n' +
		'struct Right { Leaf }\nstruct Diamond { Left\nRight }\n' +
		'struct Other { number int }\nstruct Clash { Left\nOther }\n' +
		'struct Direct { Clash\nnumber int }\n' +
		'struct Nested { Direct }\n' +
		'fn f(d Diamond, c Clash, x Direct, n Nested) {\n' +
		'd.number\nc.number\nx.number\nn.number\nd.Leaf.number\n}'
	expected := {
		'number\nc':   content.index('number int')?
		'number\nx':   -1
		'number\nn':   content.last_index('number int')?
		'number\nd':   -1
		'Leaf.number': -1
		'number\n}':   -1
	}
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_promoted_methods_keep_priority_overrides_and_callable_facts() {
	library := 'pub struct Row { pub: number int }\n' +
		'pub fn (x Row) read() Row {}\npub fn Row.make() Row {}\n' +
		'pub struct Mid { Row }\npub struct Outer { Mid\npub: read int }\n' +
		'pub fn (x Outer) number() Row {}\n' +
		'pub struct Override { Mid }\npub fn (x Override) read() Row {}\n' +
		'pub type Alias = Row\npub fn (x Alias) read() Alias {}\n' +
		'pub struct Holder { Alias }'
	content := 'import lib as api\n' +
		'fn f(x api.Outer, y api.Override, a api.Holder) {\n' +
		'x.read\nx.read().number\nx.number\nx.number().number\n' +
		'y.read().number\na.read().number\n' +
		'cb := x.read\ncb().number\n' +
		'bound := x.Mid.read\nfn [bound] () { bound().number }\n' +
		'api.Outer.make().number\n}'
	expected := {
		'read\nx':            library.index('read int')?
		'read().number\nx':   library.index('read() Row')?
		'number\nx.number()': library.index('number int')?
		'number().':          library.index('number() Row')?
		'read().number\na':   library.last_index('read() Row')?
		'read().number\ncb':  library.index('read() Alias')?
		'number\nbound':      -1
		'number }':           library.index('number int')?
		'make().':            -1
		'number\n}':          -1
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_interface_embeddings_promote_requirements_without_instance_fields() {
	library := 'pub struct Row { pub: number int }\n' +
		'pub interface Base { item Row\nread() Row }\n' +
		'pub interface Left { Base }\npub interface Right { Base }\n' +
		'pub interface Reader { Left\nRight }\n' +
		'pub interface Other { read() Row }\n' +
		'pub interface Clash { Reader\nOther }\n' +
		'pub interface Pointer { &Base }\n' +
		'pub type Alias = Base\npub interface Aliased { Alias }'
	content := 'import lib as api\n' +
		'fn f(r api.Reader, c api.Clash, p api.Pointer, a api.Aliased) {\n' +
		'r.item.number\nr.read().number\nr.Base\nr.Left\n' +
		'cb := r.read\nfn [cb] () { cb().number }\nc.read().number\n' +
		'p.item.number\na.read().number\n}'
	expected := {
		'item.number':      library.index('item Row')?
		'read().number\nr': library.index('read() Row')?
		'number\nr':        library.index('number int')?
		'Base\nr':          -1
		'Left\n':           -1
		'number }':         library.index('number int')?
		'read().number\np': -1
		'number\n}':        -1
	}
	case := MemberCase{content, library, expected}
	case.check()
}

fn test_incomplete_and_cyclic_embeddings_block_only_promoted_members() {
	content := 'struct Leaf { number int }\n' +
		'struct Missing { Leaf\nAbsent\nown int }\n' +
		'struct Cycle { Leaf\n&Cycle\nown int }\n' +
		'struct Box[T] { number int }\nstruct Applied { Box[int] }\n' +
		'struct Conditional { Leaf\n$if linux { Leaf } }\n' +
		'fn f(m Missing, c Cycle, a Applied, x Conditional) {\n' +
		'm.number\nm.own\nc.number\nc.own\na.number\nx.number\n}'
	expected := {
		'number\nm': -1
		'own\nc':    content.index('own int')?
		'number\nc': -1
		'own\na':    content.last_index('own int')?
		'number\nx': -1
		'number\n}': -1
	}
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_deep_embeddings_and_exponential_diamonds_use_bounded_iteration() {
	mut source := strings.new_builder(600000)
	source.write_string('struct Leaf { number int }\nstruct Node0 { Leaf }\n')
	for i in 1 .. 10000 {
		source.write_string('struct Node${i} { Node${i - 1} }\n')
	}
	source.write_string('fn f(x Node9999) { x.number }')
	content := source.str()
	expected := { 'number }': content.index('number int')? }
	case := MemberCase{content, '', expected}
	case.check()
	cyclic := content.replace('Node0 { Leaf', 'Node0 { Node9999')
	missing := { 'number }': -1 }
	blocked := MemberCase{cyclic, '', missing}
	blocked.check()
	mut diamond := strings.new_builder(10000)
	diamond.write_string('struct Leaf { number int }\nstruct Left0 { Leaf }\n')
	diamond.write_string('struct Right0 { Leaf }\n')
	for i in 1 .. 80 {
		parents := 'Left${i - 1}\nRight${i - 1}'
		diamond.write_string('struct Left${i} { ${parents} }\n')
		diamond.write_string('struct Right${i} { ${parents} }\n')
	}
	diamond.write_string('fn f(x Left79) { x.number }')
	wide := MemberCase{diamond.str(), '', expected}
	wide.check()
}

fn test_embedded_interfaces_in_structs_promote_only_methods() {
	content := 'struct Row { number int }\n' +
		'interface Base { item Row\nread() Row }\n' +
		'interface Reader { Base }\nstruct Outer { Reader }\n' +
		'fn f(x Outer) { x.read().number\nx.item.number\n' +
		'x.Reader.item.number\nOuter{item: Row{}} }'
	expected := {
		'read().':               content.index('read() Row')?
		'number\nx.item':        content.index('number int')?
		'item.number\nx.Reader': -1
		'number\nx.Reader':      -1
		'item.number\nOuter':    content.index('item Row')?
		'number\nOuter':         content.index('number int')?
		'item:':                 -1
	}
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_embedded_targets_and_method_results_use_declaration_imports() {
	models := 'pub struct Row { pub: number int }\n' +
		'pub struct Base { hidden int\npub: child Row }'
	methods := 'import model as result\n' +
		'pub fn (x Base) read() ![]result.Row {}'
	embeds := 'import model as data\npub type Alias = data.Base\n' +
		'pub struct Outer { Alias }'
	content := 'import lib as api\nstruct Row { number bool }\n' +
		'fn f(x api.Outer) { x.child.number\nx.Alias.read()![0].number\n' +
		'x.Alias.child.number\nx.read()!\nx.hidden\n}'
	mut sources := []hir.Region{}
	for slot, text in [models, methods, embeds, content] {
		parsed := EntryPoint.file.source(text)!
		assert parsed.diagnostics.len == 0
		mut registry := Registry{ file: FileId(slot + 1) }
		sources << registry.source(parsed.tree)!
	}
	inputs := [
		Module[&hir.Index]{'model', [sources[0].index, sources[1].index]},
		Module[&hir.Index]{'lib', [sources[2].index]},
		Module[&hir.Index]{'client', [sources[3].index]},
	]
	world := World.new(inputs, none)!
	bound := world.bind_source(sources[3])!
	expected := {
		'child.number':          models.index('child Row')?
		'number\nx.Alias.read':  models.index('number int')?
		'number\nx.Alias.child': models.index('number int')?
		'number\nx.read':        models.index('number int')?
	}
	for query, target in expected {
		point := content.index(query)?
		link := bound.definition_at(point)?
		assert link.target.symbol.owner.file == sources[0].index.file
		assert link.target.selection.start == target
	}
	method := bound.definition_at(content.index('read()!')?)?
	assert method.target.symbol.owner.file == sources[1].index.file
	assert method.target.selection.start == methods.index('read()')?
	assert bound.definition_at(content.index('hidden\n')?) == none
	assert bound.definition_at(content.index('read()!\nx.hidden')?) == none
}

fn test_embedding_aliases_share_edges_without_hiding_distinct_methods() {
	content := 'struct Row { number int }\n' +
		'fn (x Row) read() Row {}\n' +
		'type Alias = Row\nfn (x Alias) read() Alias {}\n' +
		'struct First { Alias\nRow }\nstruct Second { Row\nAlias }\n' +
		'fn f(a First, b Second) { a.read().number\nb.read().number\n' +
		'a.number\nb.number }'
	expected := {
		'read().number\nb': -1
		'read().number\na': -1
		'number\na':        -1
		'number\nb.number': content.index('number int')?
		'number }':         content.index('number int')?
	}
	case := MemberCase{content, '', expected}
	case.check()
}

fn test_missing_embedded_name_keeps_promotion_incomplete() {
	content := 'struct Leaf { number int }\n' +
		'struct Outer { Leaf\n& }\nfn f(x Outer) { x.number }'
	parsed := EntryPoint.file.source(content)!
	assert parsed.diagnostics.len > 0
	mut registry := Registry{ file: FileId(1) }
	source := registry.source(parsed.tree)!
	inputs := [Module[&hir.Index]{'app', [source.index]}]
	world := World.new(inputs, none)!
	bound := world.bind_source(source)!
	assert bound.definition_at(content.last_index('number')?) == none
}
