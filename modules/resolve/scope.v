module resolve

import modules.ast { DeclarationKind }
import modules.hir { SymbolId, Index, ItemId, Modifiers }
import modules.sequence { partition_point }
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

struct MemberSelection {
	definition ?&Definition
	rank       MemberRank
}

fn (s MemberSelection) merge(other MemberSelection) MemberSelection {
	if s.rank != other.rank {
		return if int(s.rank) > int(other.rank) { s } else { other }
	}
	left := s.definition or { return s }
	right := other.definition or { return other }
	definition := if left.id == right.id { s.definition } else { none }
	return MemberSelection{definition, s.rank}
}

struct MethodCandidate {
	name  string
	owner ItemId
}

type MethodCandidates = []MethodCandidate

fn (methods MethodCandidates) named(name string) []MethodCandidate {
	before := fn (entry MethodCandidate, key string) bool {
		return entry.name < key
	}
	start := partition_point(methods, name, before)
	mut end := start
	for end < methods.len {
		if methods[end].name != name { break }
		end++
	}
	return methods[start..end]
}

struct ScopeEntry {
	Definition
	next int
}

struct Scope {
mut:
	methods  MethodCandidates
	heads    map[string]int
	entries  []ScopeEntry
	complete bool = true
}

fn (mut s Scope) include(index &Index) {
	for slot, item in index.surface.items {
		if item.modifiers.has(.scoped) { continue }
		if hint := item.method {
			receiver := hint.receiver.name
			s.methods << MethodCandidate{receiver, index.id(slot)}
		}
		Definition.collect(mut s, index, slot)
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
