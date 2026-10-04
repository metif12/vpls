module semantic

import modules.hir { Index }
import modules.resolve { World }

pub struct ResolveModel {
pub:
	index  &Index
	world  &World
	source string
}

pub fn (m ResolveModel) verify() ?int {
	mut names := map[string]bool{}
	for item in m.index.surface.items {
		for name in item.names {
			names[name] = true
		}
	}
	mut count := 0
	for name, _ in names {
		count += m.name(name)?
	}
	return count
}

fn (m ResolveModel) name(name string) ?int {
	result := m.world.lookup(m.index.file, name)
	assert m.world.lookup(m.index.file, name) == result
	mut last := -1
	for definition in result.definitions {
		assert definition.id.item.file == m.index.file
		target := m.world.declaration(definition.id)?
		span := target.selection
		assert span.start >= last
		assert span.start < span.end && span.end <= m.source.len
		assert m.source[span.start..span.end] == definition.id.name
		last = span.start
	}
	return result.definitions.len
}
