module semantic

import modules.hir { FileSource }
import modules.syntax { Tree }

pub struct TypeSourceModel {
pub:
	tree &Tree
}

pub fn (m TypeSourceModel) verify(source &FileSource) int {
	ItemModel{m.tree}.verify(source.index.surface)
	mut names := 0
	for token in m.tree.walk() {
		if token.kind != .token || token.start == token.end {
			continue
		}
		fragment := source.at(token.start) or { continue }
		hit := fragment.references.name_at(token.start) or {
			panic('selected fragment has no type name')
		}
		assert hit.selection.start == token.start
		assert hit.selection.end == token.end
		last := source.at(token.end - 1) or { panic('missing type fragment') }
		assert last.owner == fragment.owner
		last_hit := last.references.name_at(token.end - 1) or {
			panic('missing type name')
		}
		assert last_hit == hit
		assert token.token == .identifier || token.token.is_keyword()
		origin := source.index.origin(fragment.owner) or {
			panic('missing type owner')
		}
		assert origin.range.start <= token.start
		assert origin.range.end >= token.end
		assert source.index.item(fragment.owner) != none
		names++
	}
	assert source.at(-1) == none
	assert source.at(m.tree.source.len) == none
	return names
}
