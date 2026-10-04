module semantic

import modules.ast { Children }
import modules.hir { Index, ParameterList, TypeId, TypeRefs }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { Entries, EntryIterator, TypeBindings, TypeContext, World }
import modules.syntax { Tree }
import modules.vfs { FileId }

pub struct TypeBindingModel {
pub:
	world   &World
	sources map[FileId]string
}

pub fn (m TypeBindingModel) verify(bindings TypeBindings) int {
	context := bindings.context
	rebuilt := m.world.bind_types(context, bindings.references)
	assert_bindings(bindings, rebuilt)
	mut references := []TypeId{}
	for binding in bindings.builtins.iter() {
		references << binding.reference
		assert bindings.target(binding.reference) == none
	}
	for binding in bindings.parameters.iter() {
		references << binding.reference
	}
	for binding in bindings.names.iter() {
		references << binding.reference
	}
	mut seen := map[string]bool{}
	root := bindings.references.origin(bindings.references.root())
	for id in references {
		key := id.str()
		assert key !in seen
		seen[key] = true
		assert bindings.references.get(id).kind == .named
		span := bindings.references.origin(id)
		assert span.start >= root.start && span.end <= root.end
	}
	mut count := 0
	for id in bindings.references.ids() {
		if bindings.references.get(id).kind != .named {
			assert bindings.target(id) == none
			continue
		}
		assert id.str() in seen
		count++
	}
	assert count == seen.len
	for binding in bindings.parameters.iter() {
		spelling := bindings.references.get(binding.reference).text
		expected := spelling.trim_string_left('@')
		parameter := context.parameter(binding.target)
		assert parameter.name == expected
		origin := parameter.origin or {
			assert bindings.target(binding.reference) == none
			continue
		}
		target := bindings.target(binding.reference) or {
			panic('missing parameter target')
		}
		assert target.owner == origin.owner
		assert target.selection == origin.range
		m.location(target)
		source := m.sources[context.file]
		span := origin.range
		assert origin.owner.file == context.file
		assert span.start >= 0 && span.end <= source.len
		declaration := source[span.start..span.end]
		assert declaration.trim_string_left('@') == expected
	}
	for binding in bindings.names.iter() {
		m.target(binding)
		resolved := binding.target.definition()
		actual := bindings.target(binding.reference)
		assert (actual != none) == (resolved != none)
		target := actual or { continue }
		id := resolved or { panic('missing definition') }
		assert target.owner == id.item
		assert target.selection == m.world.selection(id) or {
			panic('missing declaration selection')
		}
		m.location(target)
	}
	return count
}

pub fn (m TypeBindingModel) contexts(index &Index) (int, int) {
	mut accepted := 0
	mut rejected := 0
	for slot, owner in index.ids {
		context := TypeContext.from(index, owner) or {
			rejected++
			continue
		}
		accepted++
		names := TypeBindingModel.parameter_names(index, slot)
		if names.len == 0 {
			continue
		}
		probe := '(' + names.map('@' + it).join(',') + ')'
		parsed := Parse.type_expression(Lexed.new(probe)) or { panic(err) }
		mut roots := Children.new[ast.TypeRef](parsed.tree.root())
		typ := roots.next() or { panic('missing context probe') }
		bindings := m.world.bind_types(context, TypeRefs.lower(typ))
		assert m.verify(bindings) == names.len
		assert bindings.parameters.len() == names.len
	}
	return accepted, rejected
}

fn TypeBindingModel.parameter_names(index &Index, slot int) []string {
	mut names := map[string]bool{}
	mut current := slot
	for current >= 0 {
		item := index.surface.items[current]
		parameters := item.parameters as ParameterList
		for position in 0 .. parameters.len() {
			name := parameters.get(position)
			names[name.trim_string_left('@')] = true
		}
		current = item.parent
	}
	return names.keys()
}

fn (m TypeBindingModel) target(binding resolve.TypeBinding[resolve.TypeResolution]) {
	target := binding.target
	count := target.candidates.len()
	valid_count := match target.status() {
		.bound, .not_type { count == 1 }
		.ambiguous { count > 1 }
		.incomplete { true }
		else { count == 0 }
	}
	assert valid_count
	for candidate in target.candidates.iter() {
		span := m.world.selection(candidate.id) or { panic('missing target') }
		source := m.sources[candidate.id.item.file]
		assert span.start >= 0 && span.end <= source.len
		assert source[span.start..span.end] == candidate.id.name
	}
}

pub fn (m TypeBindingModel) tree(context TypeContext, tree &Tree) (int, int) {
	mut roots := 0
	mut names := 0
	mut stack := [tree.root().children()]
	for stack.len > 0 {
		mut walk := stack.pop()
		node := walk.next() or { continue }
		stack << walk
		if node.kind == .token {
			continue
		}
		if typ := ast.TypeRef.cast(node) {
			bindings := m.world.bind_types(context, TypeRefs.lower(typ))
			names += m.verify(bindings)
			roots++
			continue
		}
		stack << node.children()
	}
	return roots, names
}

fn (m TypeBindingModel) location(target resolve.DefinitionTarget) {
	source := m.sources[target.owner.file]
	range := target.range()
	assert range.start >= 0 && range.end <= source.len
	assert range.start <= target.selection.start
	assert target.selection.start < target.selection.end
	assert target.selection.end <= range.end
}

pub fn assert_bindings(actual &TypeBindings, expected &TypeBindings) {
	assert actual.context == expected.context
	assert actual.references == expected.references
	assert_entries(actual.builtins, expected.builtins)
	assert_entries(actual.parameters, expected.parameters)
	assert_entries(actual.names, expected.names)
	assert_entries(actual.deferred, expected.deferred)
}

pub fn assert_entries[T](actual Entries[T], expected Entries[T]) {
	assert actual.len() == expected.len()
	for slot in 0 .. actual.len() {
		equal := actual[slot] == expected[slot]
		assert equal, 'entry ${slot} differs'
	}
}
