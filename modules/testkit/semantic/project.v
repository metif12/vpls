module semantic

import modules.analysis { Project, Source }
import modules.lexer { Lexed }
import modules.resolve { DefinitionLink }
import modules.vfs { FileId }

pub struct ProjectModel {
pub:
	project &Project
}

pub fn (m ProjectModel) verify(source Source) int {
	view := source.view
	id := view.id
	tokens := Lexed.new(view.text.content)
	mut links := 0
	for slot in 0 .. tokens.kinds.len {
		token := tokens.token(slot)
		link := m.project.definition(id, token.start) or { continue }
		assert link.source.start <= token.start
		assert link.source.end >= token.end
		target := m.project.source(link.target.symbol.owner.file) or {
			panic('missing definition source')
		}
		assert target.view.id == link.target.symbol.owner.file
		range := link.target.range()
		assert range.start <= link.target.selection.start
		assert range.end >= link.target.selection.end
		target.range(range, .utf16) or { panic(err) }
		source.range(link.source, .utf16) or { panic(err) }
		target.range(link.target.selection, .utf16) or { panic(err) }
		m.reference(id, link)
		hover := m.project.hover(id, token.start) or {
			panic('missing hover at ${token.start}: ${view.text.content}')
		}
		assert hover.range == link.source
		assert hover.signature().len > 0
		hover.documentation()
		links++
	}
	assert m.project.definition(id, -1) == none
	end := view.text.content.len
	assert m.project.definition(id, end) == none
	return links
}

fn (m ProjectModel) reference(file FileId, link DefinitionLink) {
	references := m.project.references(file, link.source.start, true)
	local := references.in_file(file)
	assert local.len() > 0
	first := local.get(0)
	if first.kind == .declaration && first.range == link.source {
		return
	}
	mut start := int(first.kind == .declaration)
	mut end := local.len()
	for start < end {
		middle := start + (end - start) / 2
		past := local.get(middle).range.start < link.source.start
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	assert start < local.len()
	assert local.get(start).range == link.source
}
