module projectmodel

import modules.analysis { Project, Source }
import modules.lexer { Lexed }

pub struct Model {
pub:
	project &Project
}

pub fn (m Model) verify(source Source) int {
	view := source.document()
	id := view.id
	tokens := Lexed.new(view.text.content)
	mut links := 0
	for slot in 0 .. tokens.kinds.len {
		token := tokens.token(slot)
		link := m.project.definition(id, token.start) or { continue }
		assert link.source.selection.start == token.start
		assert link.source.selection.end == token.end
		target := m.project.source(link.target.owner.file)?
		assert target.document().id == link.target.owner.file
		range := link.target.range()
		assert range.start <= link.target.selection.start
		assert range.end >= link.target.selection.end
		target.range(range, .utf16) or { panic(err) }
		source.range(link.source.selection, .utf16) or { panic(err) }
		target.range(link.target.selection, .utf16) or { panic(err) }
		links++
	}
	assert m.project.definition(id, -1) == none
	end := view.text.content.len
	assert m.project.definition(id, end) == none
	return links
}
