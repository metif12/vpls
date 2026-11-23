module protocol

import modules.analysis { Selections }
import modules.rpc { Payload }
import modules.syntax { Tree }
import modules.testkit.text as textkit { Coordinates, TextModel }
import modules.text { Encoding, Range }
import json2

pub struct SelectionModel {
pub:
	tree &Tree
}

pub fn (m SelectionModel) chain(offset int) []int {
	target := int_min(offset, int_max(0, m.tree.source.len - 1))
	mut expected := [0, m.tree.source.len]
	mut walk := m.tree.walk()
	for node in walk {
		if node.start > target || node.end <= target {
			continue
		}
		if node.kind == .token && node.token == .whitespace {
			continue
		}
		last := expected.len - 2
		if expected[last] == node.start && expected[last + 1] == node.end {
			continue
		}
		expected << node.start
		expected << node.end
	}
	return expected
}

pub fn (m SelectionModel) verify(offsets []int, selected Selections) {
	assert selected.leaves.len == offsets.len
	for index, item in selected.ranges {
		assert item.start >= 0 && item.start <= item.end
		assert item.end <= m.tree.source.len
		assert item.parent >= -1 && item.parent < index
	}
	for index, offset in offsets {
		expected := m.chain(offset)
		mut parent := selected.leaves[index]
		for part := expected.len - 2; part >= 0; part -= 2 {
			assert parent >= 0 && parent < selected.ranges.len
			item := selected.ranges[parent]
			assert item.start == expected[part]
			assert item.end == expected[part + 1]
			parent = item.parent
		}
		assert parent == -1
	}
}

pub fn (m SelectionModel) report(offsets []int, payload Payload, encoding Encoding) ! {
	scalars := TextModel{m.tree.source}
	positions := Coordinates(scalars.boundaries(encoding))
	items := payload.decode[[]json2.Any]()!
	assert items.len == offsets.len
	for index, offset in offsets {
		m.verify_chain(offset, items[index], positions)!
	}
}

fn (m SelectionModel) verify_chain(offset int, value json2.Any, positions Coordinates) ! {
	expected := m.chain(offset)
	mut item := value as map[string]json2.Any
	for part := expected.len - 2; part >= 0; part -= 2 {
		range := json2.decode[Range](json2.encode(item['range']!))!
		assert positions.offset(range.start)! == expected[part]
		assert positions.offset(range.end)! == expected[part + 1]
		parent := item['parent'] or { break }
		assert part > 0
		item = parent as map[string]json2.Any
	}
	assert 'parent' !in item
	root := json2.decode[Range](json2.encode(item['range']!))!
	assert positions.offset(root.start)! == 0
	assert positions.offset(root.end)! == m.tree.source.len
}
