module semantic

import modules.lexer { Lexed }
import modules.hir { Index, ParameterList, Registry, Span, Surface }
import modules.syntax { Tree }
import modules.vfs { FileId }

pub struct ItemModel {
pub:
	tree &Tree
}

pub fn (m ItemModel) verify(surface Surface) {
	assert surface.items.len == surface.origins.len
	mut walk := m.tree.walk()
	mut slot := 0
	for node in walk {
		if slot == surface.items.len {
			break
		}
		item := surface.items[slot]
		origin := surface.origins[slot]
		if node.kind != item.kind || node.start != origin.range.start {
			continue
		}
		assert node.end == origin.range.end
		assert item.parent < slot
		assert item.parent >= -1
		m.names(surface, slot)
		if item.parent >= 0 {
			parent := surface.origins[item.parent].range
			assert parent.start <= origin.range.start
			assert origin.range.end <= parent.end
		}
		slot++
	}
	assert slot == surface.items.len
}

fn (m ItemModel) names(surface Surface, slot int) {
	item := surface.items[slot]
	origin := surface.origins[slot]
	assert item.names.len == origin.names.len
	for index, span in origin.names {
		assert origin.range.start <= span.start
		assert span.start < span.end && span.end <= origin.range.end
		assert m.spelling(span) == item.names[index]
	}
	assert origin.range.start <= origin.signature.start
	assert origin.signature.start <= origin.signature.end
	assert origin.signature.end <= origin.range.end
	if item.parameters is hir.ParameterError {
		assert origin.parameters.len == 0
		return
	}
	parameters := item.parameters as ParameterList
	assert parameters.len() == origin.parameters.len
	for index, span in origin.parameters {
		assert origin.range.start <= span.start
		assert span.start < span.end && span.end <= origin.range.end
		assert m.tree.source[span.start..span.end] == parameters.get(index)
	}
}

fn (m ItemModel) spelling(span Span) string {
	source := m.tree.source[span.start..span.end]
	tokens := Lexed.new(source)
	mut text := ''
	for index in 0 .. tokens.kinds.len {
		token := tokens.token(index)
		if !token.kind.is_trivia() {
			text += source[token.start..token.end]
		}
	}
	return text
}

pub fn (m ItemModel) identities(surface Surface) !&Index {
	mut registry := Registry.new(FileId(0))
	first := registry.update(surface)!
	second := registry.update(Surface.lower(m.tree))!
	assert first.ids == second.ids
	assert first.surface == second.surface
	mut seen := map[string]bool{}
	for slot, id in first.ids {
		key := id.str()
		assert key !in seen
		seen[key] = true
		origin := first.origin(id) or { panic('missing item origin') }
		item := first.item(id) or { panic('missing item') }
		assert origin == surface.origins[slot]
		assert item == surface.items[slot]
	}
	return second
}
