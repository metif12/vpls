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
	if result !is resolve.Definition { return 0 }
	definition := result as resolve.Definition
	assert definition.id.owner.file == m.index.file
	target := m.world.definition(definition.id)?
	span := target.selection
	assert span.start < span.end && span.end <= m.source.len
	assert m.source[span.start..span.end] == name
	return 1
}
