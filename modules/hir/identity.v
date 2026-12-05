module hir

import modules.syntax { Tree }
import modules.vfs { FileId }
import modules.task { Control }

@[heap; noinit]
pub struct DeclarationFile {
pub:
	file FileId @[required]
}

pub type Generation = &DeclarationFile

@[noinit]
pub struct ItemId {
	Generation
pub:
	ordinal int
}

pub fn (id ItemId) symbol() SymbolId {
	return SymbolId{.declaration, 0, id}
}

pub fn (a ItemId) == (b ItemId) bool {
	same := voidptr(a.Generation) == voidptr(b.Generation)
	return same && a.ordinal == b.ordinal
}

pub fn (a ItemId) < (b ItemId) bool {
	if a.file != b.file { return a.file < b.file }
	return a.ordinal < b.ordinal
}

@[heap; noinit]
pub struct Index {
	Generation
pub:
	surface Surface
}

pub fn (i &Index) id(slot int) ItemId {
	assert slot >= 0 && slot < i.surface.items.len
	return ItemId{i.Generation, slot + 1}
}

pub fn (i &Index) slot(id ItemId) ?int {
	if voidptr(id.Generation) != voidptr(i.Generation) { return none }
	return id.ordinal - 1
}

pub fn (i &Index) item(id ItemId) ?&Item {
	slot := i.slot(id)?
	return &i.surface.items[slot]
}

pub struct ItemChildren {
	items   []Item
	parent  int
	control Control
mut:
	cursor int
}

pub fn (i &Index) children(parent int, control Control) ItemChildren {
	return ItemChildren{i.surface.items, parent, control, parent + 1}
}

pub fn (mut c ItemChildren) next() ?int {
	for c.cursor < c.items.len {
		slot := c.cursor
		if c.control.checkpoint(slot) { return none }
		parent := c.items[slot].parent
		if parent < c.parent { return none }
		c.cursor++
		if parent == c.parent { return slot }
	}
	return none
}

pub fn (i &Index) origin(id ItemId) ?&Origin {
	slot := i.slot(id)?
	return &i.surface.origins[slot]
}

pub fn (i &Index) same_declarations(other &Index) bool {
	return voidptr(i.Generation) == voidptr(other.Generation)
}

@[noinit]
pub struct RegionOwner {
pub:
	item ItemId
	body BodyId
}

pub fn (i &Index) enclosing(region Span) ?ItemId {
	mut slot := i.surface.partition(region.start, true) - 1
	for slot >= 0 {
		origin := &i.surface.origins[slot]
		if origin.range.contains(region) { return i.id(slot) }
		slot = i.surface.items[slot].parent
	}
	return none
}

pub fn (i &Index) owner(region Span) ?RegionOwner {
	mut slot := i.enclosing(region)?.ordinal - 1
	mut nearest, mut outer := -1, -1
	for slot >= 0 {
		current := slot
		slot = i.surface.items[current].parent
		if i.surface.region_origin(current) == none { continue }
		if nearest < 0 { nearest = current }
		outer = current
	}
	if nearest < 0 { return none }
	return RegionOwner{i.id(nearest), BodyId(outer + 1)}
}

pub fn (i &Index) body_at_or_after(offset int) ?BodyId {
	if owner := i.owner(Span{offset, offset}) {
		return owner.body
	}
	start := i.surface.partition(offset, true)
	for slot in start .. i.surface.items.len {
		if i.surface.region_origin(slot) != none { return BodyId(slot + 1) }
	}
	return none
}

pub fn (i &Index) parameter(owner ItemId, slot int) ?SymbolId {
	position := i.slot(owner)?
	parameters := i.surface.items[position].parameters or { return none }
	if slot < 0 || slot >= parameters.names.len {
		return none
	}
	return SymbolId{.parameter, slot, owner}
}

@[inline]
pub fn (i &Index) declaration(owner ItemId, slot int) ?SymbolId {
	position := i.slot(owner)?
	if slot < 0 || slot >= i.surface.items[position].names.len { return none }
	return SymbolId{.declaration, slot, owner}
}

pub fn (i &Index) declaration_at(owner ItemId, point Span) ?DefinitionLink {
	origin := i.origin(owner)?
	item := i.item(owner)?
	for slot, selection in origin.selections(.declaration) {
		if !selection.contains(point) { continue }
		if item.names[slot] == '_' { return none }
		symbol := SymbolId{.declaration, slot, owner}
		target := DefinitionTarget{origin.range, symbol, selection}
		return DefinitionLink{selection, target}
	}
	return none
}

pub fn (i &Index) definition(symbol SymbolId) ?DefinitionTarget {
	origin := i.origin(symbol.owner)?
	selection := origin.selection(symbol.kind, symbol.slot)?
	return DefinitionTarget{origin.range, symbol, selection}
}

pub type BodyId = int

pub fn (index &Index) revise(before &Tree, after &Tree) &Index {
	if before.source == after.source { return index }
	surface := index.surface.revise(before, after)
	prior_items := index.surface.SharedDeclarations
	if voidptr(surface.SharedDeclarations) != voidptr(prior_items) {
		return &Index{&DeclarationFile{index.file}, surface}
	}
	origins := surface.origins
	prior := index.surface.origins
	if origins.data == prior.data && origins.len == prior.len { return index }
	return &Index{index.Generation, surface}
}

@[heap; noinit]
pub struct IndexRevision {
	file FileId
	tree &Tree
mut:
	ready ?&Index
}

pub fn (mut v IndexRevision) index() &Index {
	if index := v.ready { return index }
	index := &Index{&DeclarationFile{v.file}, Surface.lower(v.tree)}
	v.ready = index
	return index
}

pub fn (mut v IndexRevision) next(tree &Tree) &IndexRevision {
	if voidptr(v.tree) == voidptr(tree) { return &v }
	index := v.index().revise(v.tree, tree)
	return &IndexRevision{v.file, tree, index}
}

pub struct Registry {
pub:
	file FileId @[required]
mut:
	current ?&IndexRevision
}

pub fn (mut r Registry) capture(tree &Tree) &IndexRevision {
	input := if mut previous := r.current {
		previous.next(tree)
	} else {
		&IndexRevision{r.file, tree, none}
	}
	r.current = input
	return input
}

pub fn (mut r Registry) revise(tree &Tree) &Index {
	mut input := r.capture(tree)
	return input.index()
}

pub fn (mut r Registry) source(tree &Tree) !Region {
	index := r.revise(tree)
	return index.lower(tree.root())!
}
