module symbolmodel

import json2
import modules.lsp { DocumentSymbol, SymbolInformation }
import modules.rpc { Payload }
import modules.testkit.textmodel { Coordinates, TextModel }
import modules.text { Encoding }

pub struct Expected {
pub:
	name   string
	parent int
}

struct Pending {
	value  json2.Any
	parent int
}

pub struct Model {
pub:
	source       string
	encoding     Encoding
	hierarchical bool
}

pub fn (m Model) verify(payload Payload, expected []Expected) ! {
	positions := Coordinates((TextModel{m.source}).boundaries(m.encoding))
	if !m.hierarchical {
		m.verify_flat(payload, expected, positions)!
		return
	}
	roots := payload.decode[[]json2.Any]()!
	mut pending := []Pending{}
	for index := roots.len - 1; index >= 0; index-- {
		pending << Pending{roots[index], -1}
	}
	mut index := 0
	for pending.len > 0 {
		entry := pending.pop()
		data := entry.value as map[string]json2.Any
		item := json2.decode[DocumentSymbol](json2.encode(entry.value))!
		assert index < expected.len
		assert item.name == expected[index].name
		assert entry.parent == expected[index].parent
		start := positions.offset(item.selection_range.start)!
		end := positions.offset(item.selection_range.end)!
		assert m.source[start..end] == item.name
		assert positions.offset(item.range.start)! <= start
		assert end <= positions.offset(item.range.end)!
		assert item.kind >= 1 && item.kind <= 26
		parent := index
		index++
		children := data['children'] or { continue }
		items := children as []json2.Any
		for child := items.len - 1; child >= 0; child-- {
			pending << Pending{items[child], parent}
		}
	}
	assert index == expected.len
}

fn (m Model) verify_flat(payload Payload, expected []Expected,
	positions Coordinates) ! {
	items := payload.decode[[]SymbolInformation]()!
	assert items.len == expected.len
	for index, item in items {
		assert item.name == expected[index].name
		start := positions.offset(item.location.range.start)!
		end := positions.offset(item.location.range.end)!
		assert m.source[start..end].contains(item.name)
		assert item.kind >= 1 && item.kind <= 26
		parent := expected[index].parent
		if parent < 0 {
			assert item.container_name == none
			continue
		}
		assert item.container_name? == expected[parent].name
	}
}
