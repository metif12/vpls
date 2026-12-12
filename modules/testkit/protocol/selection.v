module protocol

import modules.analysis { Selection, Selections }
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

pub fn (m SelectionModel) verify(offsets []int, selected Selections) ! {
	if selected.leaves.len != offsets.len { return error('leaf count') }
	for index, item in selected.ranges {
		valid := item.start >= 0 && item.start <= item.end
		if !valid || item.end > m.tree.source.len {
			return error('selection outside document')
		}
		if index == 0 && item.parent == none { continue }
		parent := item.parent or { return error('no parent') }
		if parent < 0 || parent >= index { return error('bad parent') }
	}
	for index, offset in offsets {
		m.verify_leaf(offset, selected.ranges, selected.leaves[index])!
	}
}

fn (m SelectionModel) verify_leaf(at int, ranges []Selection, leaf int) ! {
	expected := m.chain(at)
	mut slot := leaf
	for end := expected.len; end > 0; end -= 2 {
		item := ranges[slot] or { return error('missing selection') }
		start := expected[end - 2]
		if item.start != start || item.end != expected[end - 1] {
			return error('selection extent')
		}
		if end == 2 && item.parent == none { return }
		slot = item.parent or { return error('short selection chain') }
	}
	return error('long selection chain')
}

pub fn (m SelectionModel) report(offsets []int, payload Payload, encoding Encoding) ! {
	scalars := TextModel{m.tree.source}
	positions := scalars.boundaries(encoding)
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
