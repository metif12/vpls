module resolve

import modules.project { Module }
import modules.hir { Region, Registry }
import modules.parser { EntryPoint }
import modules.vfs { FileId }

struct LanguageCase {
	content  string
	expected map[string]int
}

fn (c LanguageCase) check() Region {
	parsed := EntryPoint.file.source(c.content) or { panic(err) }
	assert parsed.diagnostics.len == 0, '${c.content}: ${parsed.diagnostics}'
	mut registry := Registry{ file: FileId(1) }
	source := registry.source(parsed.tree) or { panic(err) }
	inputs := [Module[&hir.Index]{'app', [source.index]}]
	world := World.new(inputs, none) or { panic(err) }
	bindings := world.bind_source(source) or { panic(err) }
	for query, target in c.expected {
		c.assert_definition(bindings, query, target)
	}
	return source
}

fn (c LanguageCase) assert_definition(bindings &SourceBindings,
	query string, target int) {
	point := c.content.index(query) or { panic(query) }
	link := bindings.definition_at(point) or {
		assert target < 0, query
		return
	}
	assert link.source.start == point, query
	assert link.target.selection.start == target, query
}

fn test_enum_initializer_names_resolve_module_values_without_member_fallback() {
	content := 'const base = 4\nconst first = 10\n' +
		'enum Code { first = base\nsecond = first + 2\nlast = second }\n' +
		'enum Other { one = first\ntwo = second + 0 }'
	expected := {
		'base\nsecond': content.index('base =')?
		'first +':      content.index('first = 10')?
		'second }':     -1
		'first\ntwo':   content.index('first = 10')?
		'second + 0':   -1
	}
	case := LanguageCase{content, expected}
	source := case.check()
	assert source.bodies.len == 4
	assert source.bodies[2].locals.len == 0
	assert source.bodies[3].references.map(it.name) == ['first', 'second']
}

fn test_local_enum_initializers_keep_static_boundaries() {
	content := 'const base = 2\nfn f(local int) {\n' +
		'enum Code { first = base\nsecond = first\nthird = later\n' +
		'later = local }\nafter(first) }'
	expected := {
		'base\nsecond': content.index('base =')?
		'first\nthird': -1
		'later\nlater': -1
		'local }':      -1
		'first) }':     -1
	}
	case := LanguageCase{content, expected}
	source := case.check()
	assert source.bodies.len == 2
}

fn test_enum_members_do_not_become_lexical_bindings() {
	content := 'enum Code { first\nsecond = first\nself = self\n' +
		'next = later\nlater\nduplicate = 2\nduplicate = 3\n' +
		'last = duplicate }'
	expected := {
		'first\nself':  -1
		'self\nnext':   -1
		'later\nlater': -1
		'duplicate }':  -1
	}
	case := LanguageCase{content, expected}
	case.check()
}

fn test_sql_regions_resolve_connections_tables_and_unambiguous_host_values() {
	content := 'struct Row {}\nstruct Team {}\n' +
		'fn f(db int, item int, size int, start int, changes int) {\n' +
		'sql db {\nselect size from Row left join Team\n' +
		'on size == start where size > start order by size\n' +
		'limit size offset start\ninsert item into Row\n' +
		'upsert item into Row\ndynamic update Row set changes\n' +
		'update Row set size = start\ncreate table Team\ndrop table Row\n' +
		'} or { fallback(err) } }'
	expected := {
		'db {':          content.index('db int')?
		'size from':     -1
		'Row left':      content.index('Row {}')?
		'Team\non':      content.index('Team {}')?
		'size ==':       -1
		'start where':   -1
		'size >':        -1
		'start order':   -1
		'size\nlimit':   -1
		'size offset':   content.index('size int')?
		'start\ninsert': content.index('start int')?
		'item into':     content.index('item int')?
		'Row\nupsert':   content.index('Row {}')?
		'Row set':       content.index('Row {}')?
		'changes\n':     content.index('changes int')?
		'size = start':  -1
		'start\ncreate': -1
		'Team\ndrop':    content.index('Team {}')?
		'Row\n}':        content.index('Row {}')?
		'err) }':        -1
	}
	case := LanguageCase{content, expected}
	case.check()
}

fn test_sql_host_closures_follow_captures_and_shadowing() {
	content := 'struct Row {}\nfn f(db int, value int) {\n' +
		'sql db { insert make(fn [value] () { return value }) into Row\n' +
		'select from Row limit call(fn () { return value }) }\n' +
		'{ Row := 1\nsql db { select from Row } } }'
	expected := {
		'value }) into': content.index('value int')?
		'value }) }':    -1
		'Row limit':     content.index('Row {}')?
		'Row }':         -1
	}
	case := LanguageCase{content, expected}
	case.check()
}

fn test_reflection_loops_bind_only_the_body_and_support_dynamic_members() {
	content := 'fn f[T](value T, field int) {\n' +
		'$for field in field.fields {\n' +
		'value.$(field.name)\nvalue.$field()\n' +
		'call(fn [field] () { use(field) })\n' +
		'call(fn () { hidden(field) })\n' +
		'$for method in T.methods { value.$method() }\n' +
		'}\nafter(field, method) }'
	expected := {
		'field.fields':  content.index('field int')?
		'field.name':    content.index('field in field')?
		'field()':       content.index('field in field')?
		'field) })':     content.index('field in field')?
		'field) })\n$':  -1
		'T.methods':     content.index('[T]')? + 1
		'method()':      content.index('method in')?
		'field, method': content.index('field int')?
		'method) }':     -1
		'value.$(':      content.index('value T')?
	}
	case := LanguageCase{content, expected}
	source := case.check()
	assert source.bodies[0].locals.filter(it.kind == .reflection).len == 2
}

fn test_reflection_pairs_and_discards_do_not_leak() {
	content := 'fn f[T]() { $for index, field in T.fields {\n' +
		'use(index, field) }\n$for _, other in T.fields { use(_, other) }\n' +
		'after(index, field, other)\n}'
	expected := {
		'index, field)': content.index('index, field in')?
		'field) }':      content.index('field in')?
		'_, other)':     -1
		'other) }\n':    content.index('other in')?
		'index, field,': -1
		'field, other':  -1
		'other)\n}':     -1
	}
	case := LanguageCase{content, expected}
	case.check()
}

fn test_reflection_body_duplicates_and_conditional_regions_remain_isolated() {
	content := 'fn f[T](seed int) {\n' +
		'$for field in T.fields { field := seed\nambiguous(field) }\n' +
		'$if linux { x := seed\npositive(x) }\n' +
		'$else $if windows { negative(x) }\n' +
		'$else { x := seed\nfallback(x) }\nafter(x)\n}'
	expected := {
		'field) }':        -1
		'linux':           -1
		'windows':         -1
		'x) }\n$else $if': content.index('x := seed')?
		'x) }\n$else {':   -1
		'x) }\nafter':     content.last_index('x := seed')?
		'x)\n}':           -1
	}
	case := LanguageCase{content, expected}
	case.check()
}

fn test_nested_reflection_and_sql_use_the_existing_work_stack() {
	depth := 10000
	content := 'struct Row {}\nfn f[T](db int) {' +
		'$for field in T.fields {'.repeat(depth) +
		'sql db { insert field into Row limit field }' +
		'}'.repeat(depth) + '}'
	expected := {
		'field into': content.last_index('field in T')?
		'field }':    content.last_index('field in T')?
		'Row limit':  content.index('Row {}')?
	}
	case := LanguageCase{content, expected}
	case.check()
}
