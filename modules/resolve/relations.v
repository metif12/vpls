module resolve

import arrays
import modules.hir { ItemId, SymbolId }
import modules.lexer { Identifier }
import modules.sequence { deduplicate }

pub enum HierarchyDirection {
	supertypes
	subtypes
}

struct TypeCatalog {
mut:
	interfaces []int
	concrete   []Nominal
	indirect   []int
	providers  map[string][]int
}

fn (w &World) catalog() !&TypeCatalog {
	mut facts := w.facts
	if catalog := facts.catalog { return catalog }
	mut catalog := &TypeCatalog{}
	for file in w.ids {
		w.control.poll(0)!
		scope := w.scope(file) or { continue }
		catalog.index(scope)!
	}
	w.control.poll(0)!
	facts.catalog = catalog
	return catalog
}

fn (mut c TypeCatalog) index(file FileScope) ! {
	w := file.world
	index := file.index
	symbols := w.symbols(file.module) or { return error('request cancelled') }
	for slot, item in index.surface.items {
		w.control.poll(slot)!
		typ := symbols.declared_type(index, slot) or { continue }
		if typ.kind == .interface_type {
			c.interfaces << w.member_scope(typ.owner) or { continue }
			continue
		}
		provider := c.concrete.len
		c.concrete << typ
		if typ.kind == .alias {
			c.indirect << provider
			continue
		}
		c.index_members(file, slot, symbols.receiver_methods(&item))!
	}
}

fn (mut c TypeCatalog) index_members(file FileScope, slot int,
	methods []ItemId) ! {
	w := file.world
	provider := c.concrete.len - 1
	index := file.index
	for i in index.children(slot, w.control) {
		item := &index.surface.items[i]
		if item.modifiers.has(.conditional) { continue }
		if item.kind == .embedded_type {
			c.indirect << provider
			return
		}
		if item.kind != .field_declaration { continue }
		for name in item.names { c.providers[name] << provider }
	}
	for i, method in methods {
		w.control.poll(i)!
		source := w.scope(method.file) or { continue }
		decl := source.index.item(method) or { continue }
		for name in decl.names {
			c.providers[Identifier.unescape(name)] << provider
		}
	}
}

fn (c &TypeCatalog) candidates(contract &InterfaceContract) []int {
	if contract.members.len == 0 {
		return []int{len: c.concrete.len, init: index}
	}
	first := contract.members[0].name
	mut direct := c.providers[first] or { return c.indirect }
	for member in contract.members[1..] {
		rows := c.providers[member.name] or { return c.indirect }
		if rows.len < direct.len { direct = rows[..] }
	}
	mut ids := arrays.merge(direct, c.indirect)
	deduplicate(mut ids)
	return ids
}

@[noinit]
pub struct HierarchyType {
	world &World
	typ   Nominal
}

pub fn (w &World) hierarchy_type(owner ItemId) ?HierarchyType {
	file := w.scope(owner.file)?
	slot := file.index.slot(owner)?
	typ := w.symbols(file.module)?.declared_type(file.index, slot)?
	return HierarchyType{w, typ}
}

pub fn (root HierarchyType) implementations(method ?ItemId) ![]ItemId {
	w := root.world
	if root.typ.kind != .interface_type { return [] }
	contract := w.contract(root.typ.owner, none) or {
		w.control.poll(0)!
		return []
	}
	mut target := ?ContractSelection(none)
	if id := method { target = ContractSelection(id) }
	return contract.implementations(w.catalog()!, target, [])
}

pub fn (root HierarchyType) related(direction HierarchyDirection) ![]ItemId {
	ids := match direction {
		.supertypes { root.supertypes()! }
		.subtypes { root.subtypes()! }
	}
	root.world.control.poll(0)!
	return ids
}

fn (root HierarchyType) supertypes() ![]ItemId {
	w := root.world
	members := w.facts.members
	if root.typ.kind == .interface_type {
		slot := w.member_scope(root.typ.owner) or { return [] }
		parents := members.scopes[slot].parents or { return [] }
		return parents.map(members.scopes[it.target].owner)
	}
	types := w.catalog()!
	value := root.typ.value()
	mut matches := []int{}
	mut inherited := map[int]bool{}
	for slot in types.interfaces {
		w.control.poll(0)!
		scope := members.scopes[slot]
		contract := w.contract(scope.owner, none) or { continue }
		if contract.implementation(value, none) == none { continue }
		matches << slot
		parents := scope.parents or { continue }
		for edge in parents { inherited[edge.target] = true }
	}
	mut ids := []ItemId{cap: matches.len}
	for slot in matches {
		if slot !in inherited { ids << members.scopes[slot].owner }
	}
	return ids
}

fn (root HierarchyType) subtypes() ![]ItemId {
	if root.typ.kind != .interface_type { return [] }
	w := root.world
	owner := root.typ.owner
	contract := w.contract(owner, none) or { return [] }
	slot := w.member_scope(owner) or { return [] }
	types := w.catalog()!
	mut children := []InterfaceContract{}
	mut results := []ItemId{}
	for child in types.interfaces {
		w.control.poll(0)!
		scope := w.facts.members.scopes[child]
		parents := scope.parents or { continue }
		if !parents.any(it.target == slot) { continue }
		proof := w.contract(scope.owner, none) or { continue }
		children << proof
		results << scope.owner
	}
	results << contract.implementations(types, none, children)!
	return results
}

pub fn (w &World) check_contract_rename(member SymbolId) ! {
	scope := w.scope(member.owner.file) or { return error('missing declaration') }
	index := scope.index
	item := index.item(member.owner) or { return error('stale declaration') }
	method := item.method
	if method == none && item.kind != .field_declaration { return }
	if method != none && method.kind == .static_function { return }
	owner := if receiver := method {
		resolved := w.lookup(index.file, receiver.receiver.name)
		if resolved !is Definition { return error('unresolved method receiver') }
		resolved.id.owner
	} else {
		if item.parent < 0 { return error('unnamed field owner') }
		index.id(item.parent)
	}
	name := item.names[member.slot]
	for file in w.file_ids() {
		w.control.poll(0)!
		decls := w.scope(file) or { continue }.index
		for other in decls.surface.items {
			if other.parent < 0 || name !in other.names { continue }
			parent := decls.surface.items[other.parent]
			if parent.kind != .interface_declaration { continue }
			w.check_requirement(decls.id(other.parent), member, owner)!
		}
	}
}

fn (w &World) check_requirement(owner ItemId, member SymbolId, receiver ItemId) ! {
	contract := w.contract(owner, none) or {
		return error('unresolved interface contract')
	}
	if w.hierarchy_type(receiver) == none { return error('unresolved member receiver') }
	types := w.catalog()!
	for slot in types.candidates(&contract) {
		w.control.poll(0)!
		value := types.concrete[slot].value()
		if contract.implementation(value, ContractSelection(member)) != none {
			return error('interface contracts require coordinated renames')
		}
	}
}
