module semantic

import modules.hir { Index, Registry }
import modules.parser { EntryPoint }
import modules.project { Module }
import modules.vfs { FileId }
import modules.resolve { SourceBindings, World }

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

pub struct BindingModel {
	SourceBindings
	content string
}

pub fn BindingModel.read(content string, library ?string) !BindingModel {
	parsed := EntryPoint.file.source(content)!
	assert parsed.diagnostics.len == 0, content
	mut app := Registry{ file: FileId(1) }
	region := app.source(parsed.tree)!
	mut inputs := [Module[&Index]{'app', [region.index]}]
	if dependency := library {
		syntax := EntryPoint.file.source(dependency)!
		mut lib := Registry{ file: FileId(2) }
		source := lib.source(syntax.tree)!
		inputs << Module[&Index]{'lib', [source.index]}
	}
	world := World.new(inputs, none)!
	bound := world.bind_source(region)!
	return BindingModel{bound, content}
}

pub fn (m BindingModel) expect(targets map[string]int) {
	for query, offset in targets {
		point := m.content.index(query) or { panic(query) }
		link := m.definition_at(point) or {
			assert offset < 0, query
			continue
		}
		assert link.source.start == point, query
		assert link.target.selection.start == offset, query
		assert m.definition_at(link.source.end) == none, query
	}
}
