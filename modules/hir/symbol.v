module hir

pub enum SymbolKind as u8 {
	declaration
	parameter
	local
}

@[noinit]
pub struct SymbolId {
pub:
	kind  SymbolKind
	slot  int
	owner ItemId @[required]
}

@[noinit]
pub struct LocalSource {
pub:
	source BodySource @[required]
	id     LocalId    @[required]
}

pub fn (s &FileSource) local(symbol SymbolId) ?LocalSource {
	if symbol.kind != .local {
		return none
	}
	body := s.body(symbol.owner)?
	if symbol.slot < 0 || symbol.slot >= body.body.locals.len {
		return none
	}
	return LocalSource{body, LocalId{symbol.slot}}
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
