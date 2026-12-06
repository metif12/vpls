module semantic

import modules.hir { DefinitionLink, Index, Registry }
import strings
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

struct MarkedSource {
	text string
mut:
	targets map[string]int
	uses    map[int]string
}

fn MarkedSource.parse(source string) MarkedSource {
	if !source.contains('«') { return MarkedSource{ text: source } }
	mut out := strings.new_builder(source.len)
	mut marks := MarkedSource{}
	mut cursor := 0
	for {
		start := source.index_after('«', cursor) or { break }
		out.write_string(source.substr_unsafe(cursor, start))
		at := start + '«'.len
		end := source.index_after('»', at) or { panic(source) }
		label := source.substr_unsafe(at, end)
		cursor = end + '»'.len
		marks.record(out.len, label, source.substr_unsafe(cursor, source.len))
	}
	out.write_string(source.substr_unsafe(cursor, source.len))
	return MarkedSource{ ...marks, text: out.str() }
}

fn (mut m MarkedSource) record(at int, label string, tail string) {
	target := label.starts_with('=')
	mut key := label.trim_string_left('=')
	if key == '' {
		mut end := 0
		for byte in tail {
			if !byte.is_alnum() && byte !in [`_`, `@`] { break }
			end++
		}
		assert end > 0, tail
		key = tail[..end]
	}
	if target {
		assert key !in m.targets, key
		m.targets[key] = at
	} else {
		m.uses[at] = key
	}
}

pub struct BindingModel {
	SourceBindings
pub:
	content string
}

fn (m MarkedSource) region(id FileId) !hir.Region {
	parsed := EntryPoint.file.source(m.text)!
	assert parsed.diagnostics.len == 0, m.text
	mut registry := Registry{ file: id }
	return registry.source(parsed.tree)
}

pub fn BindingModel.read(content string, library ?string) !BindingModel {
	app := MarkedSource.parse(content)
	region := app.region(FileId(1))!
	mut inputs := [Module[&Index]{'app', [region.index]}]
	mut external := map[string]int{}
	if dependency := library {
		lib := MarkedSource.parse(dependency)
		source := lib.region(FileId(2))!
		inputs << Module[&Index]{'lib', [source.index]}
		external = lib.targets
	}
	world := World.new(inputs, none)!
	bound := world.bind_source(region)!
	lookup := fn [bound] (at int) ?DefinitionLink {
		return bound.definition_at(at)
	}
	app.verify(lookup, external)
	return BindingModel{bound, app.text}
}

pub fn BodyModel.bindings(marked string) !&hir.Body {
	source := MarkedSource.parse(marked)
	body := source.region(FileId(1))!.bodies[0]
	lookup := fn [body] (point int) ?DefinitionLink {
		link := body.definition_at(point)?.link
		assert link.target.symbol.owner == body.owner
		return link
	}
	source.verify(lookup, {})
	return body
}

fn (s MarkedSource) verify(lookup fn (int) ?DefinitionLink,
	external map[string]int) {
	for point, name in s.uses {
		link := lookup(point) or {
			assert name == '?', '${point}: ${name}'
			continue
		}
		assert lookup(link.source.end) == none, name
		assert name != '?' && link.source.start == point, point.str()
		target := link.target
		if offset := s.targets[name] {
			assert target.symbol.owner.file == FileId(1), name
			assert target.selection.start == offset, name
			continue
		}
		assert target.symbol.owner.file == FileId(2), name
		assert target.selection.start == external[name] or { panic(name) }, name
	}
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
