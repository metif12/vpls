module server

import modules.analysis { Symbol }
import modules.text { Snapshot }
import modules.vfs { FileId, View }

struct SymbolMemo {
	text &Snapshot
	rows []Symbol
}

struct SymbolIndex {
mut:
	entries map[FileId]?SymbolMemo
}

fn (mut c SymbolIndex) clear() {
	c.entries = map[FileId]?SymbolMemo{}
}

fn (mut c SymbolIndex) remove(id FileId) {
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
	d.symbols.entries[view.id] = SymbolMemo{view.text, rows}
	return rows
}
