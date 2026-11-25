module hir

import modules.syntax { Tree, Element }
import modules.ast { DeclarationKind }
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

pub fn (i &Index) owner(region Span) ?ItemId {
	start := i.surface.partition(region.start, true)
	mut slot := start - 1
	mut owner := ?ItemId(none)
	for slot >= 0 {
		origin := i.surface.origins[slot].range
		item := i.surface.items[slot]
		current := slot
		slot = item.parent
		if !origin.contains(region) {
			continue
		}
		if DeclarationKind.from(item.kind) == none {
			continue
		}
		owner = i.id(current)
	}
	return owner
}

pub fn (index &Index) lower(root Element, inputs RegionInputs) !Region {
	mut buffer := BodyBuffer{}
	return buffer.lower(index, root, inputs)
}

pub fn (mut buffer BodyBuffer) lower(index &Index, root Element,
	inputs RegionInputs) !Region {
	control := inputs.control
	buffer.control = control
	buffer.frames.clear()
	buffer.value_steps.clear()
	mut lowering := RegionBuilder{ index: index, work: &buffer }
	lowering.reuse(root, inputs)
	mut bodies := []&Body{}
	mut id := BodyId(0)
	mut walk := RegionWalk{ nodes: root.walk() }
	region := Span{root.start, root.end}
	first := index.surface.partition(region.start, false)
	last := index.surface.partition(region.end, true)
	for slot in first .. last {
		control.check()!
		range := index.surface.origins[slot].range
		if range.end > root.end {
			continue
		}
		kind := index.surface.items[slot].kind
		exact := range.start == root.start && range.end == root.end
		if exact && kind == root.kind {
			id = BodyId(slot + 1)
		}
		node := walk.declaration(kind, range) or { continue }
		body := lowering.collect(node, index.id(slot)) or { continue }
		walk.covered << body.range
		bodies << body
	}
	if root.kind != .root && id == 0 {
		return error('syntax region does not belong to declaration index')
	}
	control.check()!
	return Region{
		index:     index
		input:     lowering.input
		id:        id
		fragments: lowering.fragments
		bodies:    bodies
	}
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
		name := item.names[slot]
		if name == '_' || name.contains('.') { return none }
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

pub fn (i &Index) presentation(symbol SymbolId) ?Presentation {
	origin := i.origin(symbol.owner)?
	if symbol.kind == .declaration {
		return Presentation{'', origin.signature, origin.documentation}
	}
	if symbol.kind != .parameter { return none }
	signature := origin.selection(.parameter, symbol.slot)?
	prefix := LocalKind.type_parameter.label()
	return Presentation{ prefix: prefix, signature: signature }
}

pub type BodyId = int

struct IndexedTree {
	index &Index
	tree  &Tree
}

fn (previous IndexedTree) revise(tree &Tree) &Index {
	index := previous.index
	if previous.tree.source == tree.source { return index }
	surface := index.surface.revise(previous.tree, tree)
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
		previous.revise(tree)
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
