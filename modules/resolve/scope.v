module resolve

import arrays
import modules.ast { DeclarationKind }
import modules.hir {
	Candidate,
	CandidateKind,
	Candidates,
	SymbolId,
	Index,
	Item,
	ItemId,
	Modifiers,
}
import modules.lexer { Identifier }
import modules.sequence { partition_point, sort_unique }
import modules.vfs { FileId }

pub struct Definition {
pub:
	id        SymbolId
	kind      DeclarationKind
	modifiers Modifiers
}

fn (d Definition) is_type() bool {
	return Nominal.from(d) != none
}

fn (d Definition) candidate(name string) Candidate {
	kind := match d.kind {
		.method { CandidateKind.method }
		.enum_member, .variant { CandidateKind.enum_member }
		.function { CandidateKind.function }
		.field { CandidateKind.field }
		.structure, .union_type { CandidateKind.structure }
		.type_alias, .sum_type { CandidateKind.type_name }
		.enumeration { CandidateKind.enumeration }
		.interface_type { CandidateKind.interface_type }
		.constant { CandidateKind.constant }
		.global { CandidateKind.variable }
	}
	return Candidate{name, kind, d.id}
}

pub fn (w &World) check_rename_scope(file FileId, symbol SymbolId,
	name Identifier) ! {
	owner := w.scope(symbol.owner.file) or { return error('missing declaration') }
	item := owner.index.item(symbol.owner) or { return error('stale declaration') }
	scope := w.scope(file) or { return error('missing rename input') }
	original := item.names[symbol.slot]
	if original == name.text { return }
	siblings := if item.parent < 0 {
		scope.module == owner.module
	} else {
		file == symbol.owner.file
	}
	if siblings {
		items := scope.index.surface.items
		taken := items.any(name.text in it.names && item.shares_namespace(it))
		if taken { return error('name already declared in the same scope') }
	}
	if item.parent >= 0 || item.method != none { return }
	visible := w.lookup(file, original)
	if visible !is Definition || visible.id != symbol { return }
	if w.lookup(file, name.name) != missing_name {
		return error('rename would conflict with a visible declaration')
	}
}

struct MissingExport {
	alias string
}

struct MissingMember {
	owner string
}

enum MissingName {
	value
	type_name
	function
}

type ReferenceTarget = hir.SymbolId | MissingExport | MissingMember | MissingName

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

struct ScopeEntry {
	Definition
	next int
}

struct Scope {
mut:
	ordered  []string
	methods  map[string][]ItemId
	heads    map[string]int
	entries  []ScopeEntry
	complete bool = true
}

fn (mut s Scope) include(index &Index) {
	for slot, item in index.surface.items {
		if item.modifiers.has(.scoped) { continue }
		Definition.collect(mut s, index, slot)
		receiver := item.nominal_receiver() or { continue }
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

fn (mut s Scope) collect(prefix string, mut keys []string) {
	if s.ordered.len == 0 {
		s.ordered = s.heads.keys()
		s.ordered.sort()
	}
	before := fn (name string, key string) bool { return name < key }
	start := partition_point(s.ordered, prefix, before)
	for i in start .. s.ordered.len {
		name := s.ordered[i]
		if !name.starts_with(prefix) { break }
		keys << name
	}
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

pub struct CompletionFilter {
pub:
	prefix string
	limit  int
}

fn (f CompletionFilter) collect[T](keys []string, scope T) ?Candidates {
	mut items := []Candidate{cap: int_min(keys.len, f.limit)}
	for i, name in keys {
		if scope.world.control.checkpoint(i) { return none }
		item := scope.candidate(name) or { continue }
		if items.len == f.limit { return Candidates{items, true} }
		items << item
	}
	return Candidates{items, false}
}

pub struct Namespace {
pub:
	qualifier  string
	types_only bool
}

struct VisibleNames {
	Namespace
	world &World
	file  FileScope
	local ?ReferenceCursor
}

pub type CompletionScope = Namespace | ReferenceCursor

pub fn (s CompletionScope) locals(f CompletionFilter) Candidates {
	if s is ReferenceCursor {
		return s.body.completions(s.id, f.prefix, f.limit)
	}
	return Candidates{}
}

pub fn (w &World) completions(file FileId, scope CompletionScope,
	filter CompletionFilter) ?Candidates {
	caller := w.scope(file)?
	if scope is Namespace {
		alias := scope.qualifier
		if alias != '' && w.lookup(file, alias) != missing_name { return none }
		return VisibleNames{scope, w, caller, none}.candidates(filter)
	}
	site := scope as ReferenceCursor
	ref := site.body.reference(site.id)
	if ref.unqualified() {
		return VisibleNames{Namespace{}, w, caller, site}.candidates(filter)
	}
	binder := site.binder(w)?
	if lookup := binder.member(site.id, ref) {
		return lookup.candidates(filter)
	}
	ns := Namespace{ qualifier: binder.namespace(ref)? }
	return VisibleNames{ns, w, caller, none}.candidates(filter)
}

fn (s VisibleNames) keys(prefix string) []string {
	w := s.world
	mut keys := []string{}
	if s.qualifier == '' || s.qualifier == s.file.index.surface.module_name {
		mut home := w.symbols(s.file.module) or { return [] }
		home.collect(prefix, mut keys)
	}
	imports := w.imports.bindings[s.file.module]
	builtin := imports['builtin'] or { -1 }
	if prefix != '' && s.qualifier == '' && builtin >= 0 {
		mut exports := w.symbols(builtin) or { return [] }
		exports.collect(prefix, mut keys)
	}
	for edge in s.file.index.surface.imports {
		if edge.conditional { continue }
		if s.qualifier != '' {
			if edge.alias != s.qualifier { continue }
			slot := imports[edge.path] or { continue }
			mut exports := w.symbols(slot) or { return [] }
			exports.collect(prefix, mut keys)
			continue
		}
		for name in edge.symbols {
			if name.starts_with(prefix) { keys << name }
		}
	}
	sort_unique(mut keys)
	return keys
}

fn (s VisibleNames) candidate(name string) ?Candidate {
	if site := s.local {
		if site.body.visible(site.id, name) != none { return none }
	}
	found := if s.qualifier == '' {
		s.world.unqualified(s.file.index.file, name)
	} else {
		s.world.resolve_name(s.file, s.qualifier, name)
	}
	if found !is Definition { return none }
	if s.types_only && !found.is_type() { return none }
	return found.candidate(name)
}

fn (s VisibleNames) candidates(filter CompletionFilter) Candidates {
	names := if s.file.index.surface.imports_complete {
		filter.collect(s.keys(filter.prefix), s) or { return Candidates{} }
	} else {
		Candidates{}
	}
	local := if site := s.local {
		site.body.completions(site.id, filter.prefix, filter.limit)
	} else {
		Candidates{}
	}
	ambient := s.qualifier == '' && filter.prefix == ''
	deferred := ambient && 'builtin' in s.world.imports.bindings[s.file.module]
	more := deferred || names.incomplete || local.incomplete
	if local.candidates.len == 0 { return Candidates{names.candidates, more} }
	if names.candidates.len == 0 { return Candidates{local.candidates, more} }
	items := arrays.merge(local.candidates, names.candidates)
	end := int_min(items.len, filter.limit)
	return Candidates{items[..end], more || end < items.len}
}
