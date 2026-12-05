module resolve

import arrays
import modules.ast
import modules.hir { Candidate, Candidates, Import, TypeHint }
import modules.sequence { SortedStrings, sort_unique }
import modules.vfs { FileId }

pub struct CompletionFilter {
	types_only bool
	excluded   SortedStrings
pub:
	prefix string
	limit  int
}

fn (f CompletionFilter) collect[T](keys []string, scope T) ?Candidates {
	mut items := []Candidate{cap: int_min(keys.len, f.limit)}
	for i, name in keys {
		if scope.world.control.checkpoint(i) { return none }
		if f.excluded.len > 0 && f.excluded.includes(name) { continue }
		item := scope.candidate(name) or { continue }
		if f.types_only && !item.kind.in_type_position() { continue }
		if items.len == f.limit { return Candidates{items, true} }
		items << item
	}
	return Candidates{items, false}
}

fn (f CompletionFilter) members(file FileScope, target ModuleName,
	edit ?ImportSelection) ?Candidates {
	mut symbols := file.world.symbols(target.slot)?
	members := ModuleMembers{file, symbols, target.external, edit}
	return f.collect(symbols.matching(f.prefix), members)
}

pub struct Namespace {
pub:
	qualifier string
	type_at   ?int
}

fn (ns Namespace) context(index &hir.Index) ?TypeContext {
	at := ns.type_at?
	owner := index.owner(hir.Span{at, at})?
	return TypeContext.from(index, owner.item)
}

fn (ns Namespace) candidates(file FileScope,
	filter CompletionFilter) ?Candidates {
	context := ns.context(file.index)
	names := CompletionFilter{ ...filter, types_only: ns.type_at != none }
	if ns.qualifier == '' {
		scope := VisibleNames{file, none, context}
		return scope.candidates(names)
	}
	target := file.namespace(ns.qualifier, context)?
	return names.members(file, target, none)
}

pub struct ImportSelection {
pub:
	source  &Import @[required]
	editing string
}

fn (s ImportSelection) accepts(file FileScope, name string,
	found Definition) bool {
	if file.select(name, found) != Resolution(found) { return false }
	selected := file.index.surface.selected
	if name !in selected { return true }
	if name != s.editing { return false }
	if selected[name] == none { return false }
	return s.source.symbols.includes(name)
}

struct ModuleMembers {
	FileScope
	symbols  &Scope
	external bool
	edit     ?ImportSelection
}

fn (m ModuleMembers) candidate(name string) ?Candidate {
	found := m.symbols.resolve(name, m.external)
	if found !is Definition { return none }
	if edit := m.edit {
		if !edit.accepts(m.FileScope, name, found) { return none }
	}
	return Candidate.declared(name, found.kind, found.id)
}

pub struct RecordFields {
	ReferenceCursor
pub:
	used SortedStrings
}

fn (s RecordFields) candidates(file FileScope,
	filter CompletionFilter) ?Candidates {
	env := TypeEnvironment{
		world:   file.world
		context: TypeContext.from(file.index, s.body.owner)?
		site:    s.ReferenceCursor
	}
	hint := TypeHint.reference(s.body, s.id)?
	owner := TypeReceiver{env.instantiate(hint)?}
	lookup := MemberLookup.from(owner, file.world, file.module, .field)?
	return lookup.candidates(CompletionFilter{ ...filter, excluded: s.used })
}

struct VisibleNames {
	FileScope
	local ?ReferenceCursor
	types ?TypeContext
}

pub type CompletionScope = ImportSelection
	| Namespace
	| RecordFields
	| ReferenceCursor

pub fn (s CompletionScope) locals(f CompletionFilter) Candidates {
	if s is ReferenceCursor {
		return s.body.completions(s.id, f.prefix, f.limit)
	}
	return Candidates{}
}

pub fn (w &World) completions(file FileId, scope CompletionScope,
	filter CompletionFilter) ?Candidates {
	caller := w.scope(file)?
	if scope is ImportSelection {
		target := caller.module_for(scope.source)
		if target !is ModuleName { return none }
		return filter.members(caller, target, scope)
	}
	if scope is RecordFields { return scope.candidates(caller, filter) }
	if scope is Namespace { return scope.candidates(caller, filter) }
	site := scope as ReferenceCursor
	ref := site.body.reference(site.id)
	if ref.unqualified() {
		return VisibleNames{caller, site, none}.candidates(filter)
	}
	binder := site.binder(w)?
	if lookup := binder.member(site.id, ref) {
		return lookup.candidates(filter)
	}
	target := binder.namespace(ref)?
	return filter.members(caller, target, none)
}

fn (s VisibleNames) keys(prefix string) []string {
	mut home := s.world.symbols(s.module) or { return [] }
	mut keys := []string{}
	keys << home.matching(prefix)
	if types := s.types { types.parameter_names(prefix, mut keys) }
	builtin := s.world.imports.bindings[s.module]['builtin'] or { -1 }
	if prefix != '' && builtin >= 0 {
		mut exports := s.world.symbols(builtin) or { return [] }
		keys << exports.matching(prefix)
	}
	for edge in s.index.surface.imports {
		if edge.conditional { continue }
		if edge.alias.starts_with(prefix) { keys << edge.alias }
		keys << edge.symbols.prefixed(prefix)
	}
	sort_unique(mut keys)
	return keys
}

fn (s VisibleNames) candidate(name string) ?Candidate {
	if site := s.local {
		if site.body.visible(site.id, name) != none { return none }
	}
	if types := s.types {
		if id := types.parameter(name) {
			return Candidate{name, .type_parameter, id}
		}
	}
	found := s.unqualified(name)
	if found is ModuleName {
		return Candidate{ name: name, kind: .module_name }
	}
	if found !is Definition { return none }
	return Candidate.declared(name, found.kind, found.id)
}

fn (s VisibleNames) candidates(filter CompletionFilter) Candidates {
	names := if s.index.surface.imports_complete {
		filter.collect(s.keys(filter.prefix), s) or { return Candidates{} }
	} else {
		Candidates{}
	}
	local := if site := s.local {
		site.body.completions(site.id, filter.prefix, filter.limit)
	} else {
		Candidates{}
	}
	ambient := filter.prefix == ''
	deferred := ambient && 'builtin' in s.world.imports.bindings[s.module]
	more := deferred || names.incomplete || local.incomplete
	if local.candidates.len == 0 { return Candidates{names.candidates, more} }
	if names.candidates.len == 0 { return Candidates{local.candidates, more} }
	items := arrays.merge(local.candidates, names.candidates)
	end := int_min(items.len, filter.limit)
	return Candidates{items[..end], more || end < items.len}
}

pub struct ImportSearch {
	VisibleNames
pub:
	qualifier  string
	types_only bool
}

pub fn (w &World) import_search(file FileId,
	scope CompletionScope) ?ImportSearch {
	caller := w.scope(file)?
	if !caller.index.surface.imports_complete { return none }
	if scope is Namespace {
		types := scope.context(caller.index)
		typed := scope.type_at != none
		visible := VisibleNames{caller, none, types}
		return ImportSearch{visible, scope.qualifier, typed}
	}
	if scope !is ReferenceCursor { return none }
	site := scope as ReferenceCursor
	ref := site.body.reference(site.id)
	visible := VisibleNames{caller, site, none}
	if ref.unqualified() { return ImportSearch{visible, '', false} }
	base := ref.qualifier(site.body)?
	receiver := site.body.reference(base)
	root := ReferenceCursor{site.body, base}
	receiver_scope := VisibleNames{caller, root, none}
	return ImportSearch{receiver_scope, receiver.name, false}
}

fn (s VisibleNames) shadows(name string) bool {
	if site := s.local {
		if site.body.visible(site.id, name) != none { return true }
	}
	context := s.types or { return false }
	return context.parameter(name) != none
}

fn (s ImportSearch) available(name string) bool {
	if s.shadows(name) { return false }
	if s.lookup(name) != missing_name { return false }
	if 'builtin' !in s.world.imports.bindings[s.module] { return true }
	return s.world.imported(s.module, 'builtin', name) == missing_name
}

pub struct ImportBinding {
pub:
	alias     string
	selective bool
}

pub fn (s ImportSearch) accepts_query(name string, exact bool) bool {
	if s.qualifier != '' { return s.available(s.qualifier) }
	return name != '' && (!exact || s.available(name))
}

pub fn (s ImportSearch) binding(path string, name string,
	kind ast.DeclarationKind) ?ImportBinding {
	typ := NominalKind.from(kind) != none
	if s.types_only && !typ { return none }
	base := path.all_after_last('.')
	qualified := s.qualifier != ''
	if qualified && base != s.qualifier { return none }
	if !qualified && !s.available(name) { return none }
	symbol := typ || kind == .function
	selectable := symbol && !qualified && name != base
	for edge in s.index.surface.imports {
		if edge.path != path { continue }
		if qualified { return none }
		if edge.conditional || edge.alias == '_' { return none }
		if s.shadows(edge.alias) { return none }
		module_name := s.lookup(edge.alias)
		if module_name !is ModuleName { return none }
		return ImportBinding{module_name.name, selectable}
	}
	binding := ImportBinding{base, selectable}
	if qualified || s.available(base) { return binding }
	parts := path.split('.')
	for start := parts.len - 2; start >= 0; start-- {
		alias := parts[start..].join('_')
		if !s.available(alias) { continue }
		return ImportBinding{alias, false}
	}
	return none
}
