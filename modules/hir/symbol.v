module hir

pub enum SymbolKind as u8 {
	declaration
	parameter
	local
}

@[noinit]
pub struct SymbolId {
	kind SymbolKind
	slot int
pub:
	owner ItemId @[required]
}

pub fn (a SymbolId) < (b SymbolId) bool {
	if a.owner != b.owner {
		return a.owner < b.owner
	}
	if a.kind != b.kind {
		return int(a.kind) < int(b.kind)
	}
	return a.slot < b.slot
}

pub fn (id LocalId) symbol(owner ItemId) SymbolId {
	return SymbolId{.local, id.index, owner}
}

pub fn (i &Index) parameter(owner ItemId, slot int) ?SymbolId {
	item := i.item(owner)?
	parameters := match item.parameters {
		ParameterList { item.parameters }
		ParameterError { return none }
	}
	if slot < 0 || slot >= parameters.len() {
		return none
	}
	return SymbolId{.parameter, slot, owner}
}
