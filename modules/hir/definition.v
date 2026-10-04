module hir

pub struct DefId {
pub:
	item ItemId @[required]
	name string @[required]
}

pub fn (i &Index) declaration(id DefId) ?NameSite[SymbolId] {
	origin := i.origin(id.item)?
	slot := i.slots[id.item.serial]
	index := i.surface.items[slot].names.index(id.name)
	if index < 0 {
		return none
	}
	symbol := SymbolId{.declaration, index, id.item}
	return NameSite[SymbolId]{symbol, origin.names[index]}
}
