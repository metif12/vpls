module server

import modules.analysis { Symbol }
import modules.text { Snapshot }
import modules.vfs { FileId, View }

struct SymbolMemo {
	text &Snapshot
	rows []Symbol
}

fn (m SymbolMemo) cost() int {
	mut bytes := int(sizeof(?SymbolMemo)) + int(sizeof(FileId))
	bytes += m.rows.cap * int(sizeof(Symbol))
	bytes += m.text.storage_bytes()
	for row in m.rows {
		bytes += row.name.len + 1
	}
	return bytes
}

struct SymbolCache {
mut:
	entries map[FileId]?SymbolMemo
	bytes   int
	budget  int = 8 * 1024 * 1024
}

pub fn (mut s Session) set_symbol_budget(bytes int) ! {
	if bytes < 0 {
		return error('negative symbol cache budget')
	}
	s.documents.symbols.budget = bytes
	s.documents.symbols.clear()
}

fn (mut c SymbolCache) clear() {
	c.entries = map[FileId]?SymbolMemo{}
	c.bytes = 0
}

fn (mut c SymbolCache) remove(id FileId) {
	if id !in c.entries {
		return
	}
	c.entries[id] = none
	c.entries.delete(id)
}

fn (mut d Documents) symbol_rows(view View) ![]Symbol {
	if memo := d.symbols.entries[view.id] {
		same_snapshot := voidptr(memo.text) == voidptr(view.text)
		if same_snapshot { return memo.rows }
	}
	d.symbols.remove(view.id)
	analyzed := d.analyze(view)!
	rows := analyzed.file.symbols()
	memo := SymbolMemo{view.text, rows}
	cost := memo.cost()
	if cost > d.symbols.budget {
		return rows
	}
	if d.symbols.bytes + cost > d.symbols.budget {
		d.symbols.clear()
	}
	d.symbols.entries[view.id] = memo
	d.symbols.bytes += cost
	return rows
}
