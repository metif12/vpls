module protocol

import json2
import modules.server { Session }
import modules.lsp { DocumentSymbol, SymbolInformation }
import modules.rpc { Id, Payload, Request, Response }
import modules.testkit.text as textkit { Coordinates, TextModel }
import modules.text { Encoding }

pub struct ExpectedSymbol {
pub:
	name   string
	parent int
}

struct PendingSymbol {
	value  json2.Any
	parent int
}

pub struct SymbolModel {
pub:
	source       string
	encoding     Encoding
	hierarchical bool
}

pub fn SymbolModel.request(mut session Session, query string) Response {
	params := Payload.from(lsp.WorkspaceSymbolParams{query})
	request := Request{Id(i32(1)), 'workspace/symbol', params}
	return session.handle(request) as Response
}

pub fn SymbolModel.search(mut session Session,
	query string) ![]SymbolInformation {
	outcome := SymbolModel.request(mut session, query).outcome
	if outcome is rpc.RemoteError { return error(outcome.message) }
	payload := outcome as Payload
	return payload.decode[[]SymbolInformation]()
}

pub fn (m SymbolModel) verify(payload Payload, expected []ExpectedSymbol) ! {
	positions := (TextModel{m.source}).boundaries(m.encoding)
	if !m.hierarchical {
		m.verify_flat(payload, expected, positions)!
		return
	}
	roots := payload.decode[[]json2.Any]()!
	mut pending := []PendingSymbol{}
	for index := roots.len - 1; index >= 0; index-- {
		pending << PendingSymbol{roots[index], -1}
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
			pending << PendingSymbol{items[child], parent}
		}
	}
	assert index == expected.len
}

fn (m SymbolModel) verify_flat(payload Payload, expected []ExpectedSymbol,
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
		container := item.container_name or { panic('missing container') }
		assert container == expected[parent].name
	}
}
