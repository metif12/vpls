module semantic

import modules.hir { Region }
import modules.syntax { Tree }

pub struct TypeSourceModel {
pub:
	tree &Tree
}

pub fn (m TypeSourceModel) verify(source &Region) int {
	ItemModel{m.tree}.verify(source.index.surface)
	mut ranges := map[int]int{}
	for fragment in source.fragments {
		origin := source.index.origin(fragment.owner) or {
			panic('missing owner')
		}
		for site in fragment.references.sites {
			span := site.selection
			assert origin.range.contains(span)
			assert span.start !in ranges
			ranges[span.start] = span.end
		}
	}
	mut names := 0
	for token in m.tree.walk() {
		if token.kind != .token { continue }
		end := ranges[token.start] or { continue }
		assert end == token.end
		assert token.token.is_word()
		names++
	}
	assert names == ranges.len
	return names
}
