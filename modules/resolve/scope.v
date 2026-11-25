module resolve

import modules.ast { DeclarationKind }
import modules.hir { SymbolId, Index, Item, ItemId, Modifiers }
import modules.lexer { Identifier }

pub struct Definition {
pub:
	id        SymbolId
	kind      DeclarationKind
	modifiers Modifiers
}

fn Definition.collect[T](mut s T, index &Index, slot int) {
	item := index.surface.items[slot]
	if item.kind == .comptime_for {
		s.complete = false
	}
	if item.modifiers.has(.method) {
		return
	}
	kind := DeclarationKind.from(item.kind) or { return }
	for ordinal, name in item.names {
		if name == '_' || name.contains('.') {
			continue
		}
		id := index.declaration(index.id(slot), ordinal) or { continue }
		definition := Definition{id, kind, item.modifiers}
		s.append(name, definition)
	}
}

fn (d Definition) is_type() bool {
	return Nominal.from(d) != none
}

pub enum Unresolved {
	missing
	ambiguous
	incomplete
}

pub type Resolution = Definition | Unresolved

fn (r Resolution) merge(other Resolution) Resolution {
	if r == incomplete_scope || other == incomplete_scope {
		return incomplete_scope
	}
	if r == missing_name { return other }
	if other == missing_name { return r }
	return ambiguous_name
}

pub const missing_name = Resolution(Unresolved.missing)

pub const ambiguous_name = Resolution(Unresolved.ambiguous)

pub const incomplete_scope = Resolution(Unresolved.incomplete)

struct ScopeEntry {
	Definition
	next int
}

struct Scope {
mut:
	methods  map[string][]ItemId
	heads    map[string]int
	entries  []ScopeEntry
	complete bool = true
}

fn (mut s Scope) include(index &Index) {
	for slot, item in index.surface.items {
		if item.modifiers.has(.scoped) { continue }
		Definition.collect(mut s, index, slot)
		hint := item.method or { continue }
		receiver := hint.receiver.name
		mut methods := s.methods[receiver] or { []ItemId{} }
		methods << index.id(slot)
		s.methods[receiver] = methods
	}
}

fn (mut s Scope) append(name string, definition Definition) {
	key := Identifier.unescape(name)
	s.entries << ScopeEntry{definition, s.heads[key]}
	s.heads[key] = s.entries.len
}

fn (s &Scope) resolve(name string, external bool) Resolution {
	if !s.complete { return incomplete_scope }
	mut result := Resolution(Unresolved.missing)
	mut cursor := s.heads[name]
	for cursor > 0 {
		entry := s.entries[cursor - 1]
		cursor = entry.next
		flags := entry.modifiers
		if external && !flags.has(.exported) { continue }
		if flags.has(.conditional) { return incomplete_scope }
		result = result.merge(entry.Definition)
	}
	return result
}

fn (s &Scope) receiver_methods(item &Item) []ItemId {
	if item.names.len != 1 { return [] }
	name := Identifier.unescape(item.names[0])
	return s.methods[name] or { []ItemId{} }
}

fn (s &Scope) declared_type(index &Index, slot int) ?Nominal {
	item := &index.surface.items[slot]
	kind := NominalKind.owner(item.kind)?
	if item.parent >= 0 || item.names.len != 1 { return none }
	if item.modifiers.has(.incomplete) { return none }
	if item.parameters?.names.len != 0 { return none }
	name := Identifier.unescape(item.names[0])
	decl := s.resolve(name, false)
	owner := index.id(slot)
	if decl !is Definition || decl.id.owner != owner { return none }
	return Nominal{owner, kind}
}
