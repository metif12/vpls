module hir

pub struct DefId {
pub:
	item ItemId @[required]
	name string @[required]
}

pub fn (i &Index) selection(id DefId) ?Span {
	origin := i.origin(id.item)?
	slot := i.slots[id.item.serial]
	for index, name in i.surface.items[slot].names {
		if name == id.name {
			return origin.names[index]
		}
	}
	return none
}
