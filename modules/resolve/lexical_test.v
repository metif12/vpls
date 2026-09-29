module resolve

import modules.hir { Registry }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.vfs { FileId }

fn lexical_source(content string) Lexical {
	parsed := Parse.file(Lexed.new(content)) or { panic(err) }
	assert parsed.diagnostics.len == 0, content
	mut registry := Registry.new(FileId(1))
	source := registry.source(parsed.tree) or { panic(err) }
	return Lexical.new(source.bodies[0])
}

fn (l &Lexical) verify(content string, expected map[string]int) {
	for query, target in expected {
		start := content.index(query) or { panic(query) }
		offset := start + (query.index('(') or { -1 }) + 1
		if target < 0 {
			assert l.definition_at(offset) == none, query
			continue
		}
		link := l.definition_at(offset) or { panic(query) }
		assert link.source.start == offset, query
		assert link.target.selection.start == target, query
		assert link.target.owner == l.source.owner
	}
}

fn test_lexical_shadowing_initializers_and_sibling_scopes() {
	content := 'fn f(x int) { before(x)\n' +
		'{ x := init(x)\ninside(x) }\n' +
		'{ sibling(x) }\nafter(x)\nmissing(y)\ny := 1\nlast(y) }'
	parameter := content.index('x int')?
	local := content.index('x :=')?
	y := content.index('y :=')?
	expected := {
		'before(x)':  parameter
		'init(x)':    parameter
		'inside(x)':  local
		'sibling(x)': parameter
		'after(x)':   parameter
		'missing(y)': -1
		'last(y)':    y
	}
	lexical_source(content).verify(content, expected)
}

fn test_lexical_tuple_bindings_are_simultaneous_and_ignore_discard() {
	content := 'fn f(x int, y int) { { x, y, _ := pair(x, y)\n' +
		'first(x)\nsecond(y)\ndiscard(_) } }'
	x := content.index('x, y, _')?
	y := x + 3
	expected := {
		'pair(x':     content.index('x int')?
		'first(x)':   x
		'second(y)':  y
		'discard(_)': -1
	}
	lexical_source(content).verify(content, expected)
}

fn test_lexical_loop_bindings_do_not_leak_or_bind_the_iterable() {
	content := 'fn f(x int) { for x in iterable(x) { inside(x) }\n' +
		'after(x)\nfor i := init(x); test(i); i++ { body(i) }\n' +
		'outside(i) }'
	parameter := content.index('x int')?
	iterator := content.index('for x')? + 4
	index := content.index('i :=')?
	expected := {
		'iterable(x)': parameter
		'inside(x)':   iterator
		'after(x)':    parameter
		'init(x)':     parameter
		'test(i)':     index
		'body(i)':     index
		'outside(i)':  -1
	}
	lexical_source(content).verify(content, expected)
}

fn test_lexical_ambiguous_redeclarations_do_not_pick_arbitrary_targets() {
	content := 'fn f(x int) { x := 1\nambiguous(x)\n' +
		'{ x := 2\ninner(x) }\nlast(x) }'
	expected := {
		'ambiguous(x)': -1
		'inner(x)':     content.index('x := 2')?
		'last(x)':      -1
	}
	lexical_source(content).verify(content, expected)
}

fn test_lexical_excludes_implicit_bindings_and_nested_callable_scopes() {
	content := 'fn f(x int, err int) {\n' +
		'if x := next() { guard(x) } else { otherwise(x) }\n' +
		'next() or { handler(err) }\n' +
		'callback := fn [x] (x int) { captured(x) }\n' +
		'items := []int{len: 2, init: x}\n' +
		'after(x) }'
	expected := {
		'guard(x)':     -1
		'otherwise(x)': -1
		'handler(err)': -1
		'captured(x)':  -1
		'after(x)':     content.index('x int')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_lexical_receiver_escaped_names_and_declaration_sites() {
	content := 'fn (self Item) f(@type int) { value := @type\n' +
		'use(self.field)\nnext(@type)\nlast(value) }'
	parameter := content.index('@type int')?
	expected := {
		'use(self':    content.index('self Item')?
		'next(@type)': parameter
		'last(value)': content.index('value :=')?
		'@type int':   parameter
	}
	lexical_source(content).verify(content, expected)
	binding := lexical_source(content)
	field := content.index('field')?
	assert binding.definition_at(field) == none
	assert binding.definition_at(content.index('fn')?) == none
}

fn test_lexical_match_branches_assignments_and_interpolation() {
	content := 'fn f(x int) { match x { 1 { y := x\nfirst(y) }\n' +
		'else { missing(y)\nx += 1\nsecond(x) } }\n' +
		's := "\${x}"\nlast(x) }'
	expected := {
		'first(y)':   content.index('y :=')?
		'missing(y)': -1
		'second(x)':  content.index('x int')?
		'last(x)':    content.index('x int')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_lexical_local_types_shadow_values_without_leaking_members() {
	content := 'fn f(Item int) { { struct Item { field int }\n' +
		'inside(Item)\nmissing(field) }\noutside(Item) }'
	expected := {
		'inside(Item)':   content.index('struct Item')? + 7
		'missing(field)': -1
		'outside(Item)':  content.index('Item int')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_lexical_implicit_array_predicates_do_not_capture_outer_it() {
	content := 'fn f(xs []int, it int) {\n' +
		'xs.map(map_use(it))\nxs.filter(filter_use(it))\n' +
		'xs.any(any_use(it))\nxs.all(all_use(it))\n' +
		'xs.@map(escaped(it))\nxs.method(ordinary(it))\nafter(it) }'
	parameter := content.index('it int')?
	expected := {
		'map_use(it)':    -1
		'filter_use(it)': -1
		'any_use(it)':    -1
		'all_use(it)':    -1
		'escaped(it)':    -1
		'ordinary(it)':   parameter
		'after(it)':      parameter
	}
	lexical_source(content).verify(content, expected)
}

fn test_lexical_completion_order_keeps_nested_initializers_separate() {
	content := 'fn f(seed int) {\n' +
		'x := if seed > 0 { x := seed\ninside(x)\nx } else { seed }\n' +
		'after(x)\n{ x := init(x)\nlast(x) } }'
	expected := {
		'inside(x)': content.index('x := seed')?
		'after(x)':  content.index('x := if')?
		'init(x)':   content.index('x := if')?
		'last(x)':   content.index('x := init')?
	}
	lexical_source(content).verify(content, expected)
}
