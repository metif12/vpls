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

pub fn (i &Index) owner(region Span) ?RegionOwner {
	mut slot := i.surface.partition(region.start, true) - 1
	mut nearest, mut outer := -1, -1
	for slot >= 0 {
		current := slot
		slot = i.surface.items[current].parent
		origin := i.surface.region_origin(current) or { continue }
		if !origin.range.contains(region) { continue }
		if nearest < 0 { nearest = current }
		outer = current
	}
	if nearest < 0 { return none }
	return RegionOwner{i.id(nearest), BodyId(outer + 1)}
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

pub fn (i &Index) declaration_target(owner ItemId) ?DefinitionTarget {
	return i.definition(SymbolId{.declaration, 0, owner})
}

pub fn (i &Index) definition(symbol SymbolId) ?DefinitionTarget {
	origin := i.origin(symbol.owner)?
	selection := origin.selection(symbol.kind, symbol.slot)?
	return DefinitionTarget{origin.range, symbol, selection}
}

pub type BodyId = int

struct IndexedTree {
	index &Index
	tree  &Tree
}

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

pub struct Registry {
pub:
	file FileId @[required]
mut:
	current ?IndexedTree
}

pub fn (mut r Registry) revise(tree &Tree) &Index {
	index := if previous := r.current {
		previous.index.revise(previous.tree, tree)
	} else {
		&Index{&DeclarationFile{r.file}, Surface.lower(tree)}
	}
	r.current = IndexedTree{index, tree}
	return index
}

pub fn (mut r Registry) source(tree &Tree) !Region {
	index := r.revise(tree)
	return index.lower(tree.root())!
}
