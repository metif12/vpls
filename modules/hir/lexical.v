module hir

import modules.ast { DeclarationKind }
import modules.lexer { Identifier }
import modules.task { Control }
import modules.sequence { partition_point }

pub struct LocalEntry {
pub:
	id        LocalId
	duplicate bool
}

struct ScopedLocal {
	local &Local
	id    LocalId
}

fn (a &ScopedLocal) by_scope(b &ScopedLocal) int {
	if a.local.scope != b.local.scope {
		return a.local.scope.index - b.local.scope.index
	}
	return a.id.index - b.id.index
}

fn (k ScopedLocal) visible_before(point [2]int) bool {
	if k.local.scope.index != point[0] { return k.local.scope.index < point[0] }
	return k.local.visible <= point[1]
}

type LocalNames = []ScopedLocal

fn (names LocalNames) lower_bound(name string) int {
	return partition_point(names, name, fn (l ScopedLocal, key string) bool {
		return l.local.name < key
	})
}

fn LocalNames.from(locals []Local) LocalNames {
	mut names := LocalNames{ cap: locals.len }
	for slot in 0 .. locals.len {
		names << ScopedLocal{&locals[slot], LocalId{slot}}
	}
	if names.len < 2 { return names }
	names.sort_with_compare(fn (a &ScopedLocal, b &ScopedLocal) int {
		left, right := a.local, b.local
		order := left.name.compare(right.name)
		if order != 0 { return order }
		return a.by_scope(b)
	})
	return names
}

type LocalGroup = []ScopedLocal

fn (names LocalNames) group(name string) LocalGroup {
	start := names.lower_bound(name)
	if start == names.len || names[start].local.name != name {
		return names[start..start]
	}
	return names.group_at(start)
}

fn (names LocalNames) group_at(start int) LocalGroup {
	tail := names[start..]
	name := tail[0].local.name
	if tail.len == 1 || tail[1].local.name != name { return tail[..1] }
	end := partition_point(tail, name, fn (l ScopedLocal, key string) bool {
		return l.local.name == key
	})
	return tail[..end]
}

fn (group LocalGroup) visible(s NameScope) ?LocalEntry {
	mut scope := s.scope
	for {
		point := [scope.index, s.at]!
		end := partition_point(group, point, ScopedLocal.visible_before)
		last := group[end - 1] or { return none }
		owner := last.local.scope
		if !s.body.contains(owner, scope) {
			if end == 1 { return none }
			scope = s.body.scopes[scope.index].parent
			continue
		}
		if last.local.visible <= s.at {
			duplicate := end > 1 && group[end - 2].local.scope == owner
			return LocalEntry{last.id, duplicate}
		}
		scope = owner
	}
	return none
}

pub enum CandidateKind as u8 {
	type_parameter
	module_name
	structure
	interface_type
	enumeration
	type_name
	constant
	function
	enum_member
	variable
	field
	method
}

pub fn (kind CandidateKind) in_type_position() bool {
	return match kind {
		.structure, .interface_type, .enumeration { true }
		.module_name, .type_name, .type_parameter { true }
		else { false }
	}
}

pub struct Candidate {
pub:
	name   string
	kind   CandidateKind
	symbol ?SymbolId
}

pub fn (a Candidate) < (b Candidate) bool {
	return a.name < b.name
}

pub fn Candidate.declared(name string, declaration DeclarationKind,
	id ?SymbolId) Candidate {
	kind := match declaration {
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
	return Candidate{name, kind, id}
}

pub struct Candidates {
pub:
	candidates []Candidate
	incomplete bool
}

@[noinit]
pub struct LocalRename {
	target LocalId
pub:
	body   &Body
	name   string
	ranges []Span
}

pub fn LocalRename.new(site LocalSource, control Control) !LocalRename {
	body := site.source
	original := body.original(site.id) or {
		return error('unresolved capture')
	}
	local := body.local(original)
	supported := match local.kind {
		.parameter, .receiver { true }
		.variable, .iterator, .receive, .guard { true }
		else { false }
	}
	if !supported {
		return error('expected an explicit local value binding')
	}
	target := LocalSource{body, original}
	occurrences := target.occurrences(control)!
	ranges := occurrences.rename_ranges()!
	rename := LocalRename{original, body, local.name, ranges}
	rename.unique(body.names.group(local.name))!
	return rename
}

pub fn (r &LocalRename) check(name Identifier) ! {
	reserved := match name.name {
		'map', 'thread' { true }
		else { TypeClass.builtin(name.name) != none }
	}
	if name.name[0] == `_` || reserved {
		return error('reserved local name')
	}
	if !name.name.is_lower() {
		return error('local names must use snake_case')
	}
	if name.name == r.name { return }
	body := r.body
	old := body.names.group(r.name)
	current := body.names.group(name.name)
	mut renamed := LocalGroup{ cap: current.len + old.len }
	renamed << current
	mut kept := LocalGroup{}
	for entry in old {
		if r.selected(entry.id) { renamed << entry } else { kept << entry }
	}
	renamed.sort_with_compare(ScopedLocal.by_scope)
	r.unique(renamed)!
	for id in body.uses() {
		ref := body.reference(id)
		if !ref.unqualified() || ref.name !in [r.name, name.name] { continue }
		scope := body.names_at(id)
		group := if ref.name == r.name { old } else { current }
		before := group.visible(scope)
		moves := if entry := before { r.selected(entry.id) } else { false }
		after := if moves || ref.name == name.name { renamed } else { kept }
		if before != after.visible(scope) {
			return error('rename would change name resolution')
		}
	}
}

fn (r &LocalRename) selected(id LocalId) bool {
	original := r.body.original(id) or { return false }
	return original == r.target
}

fn (r &LocalRename) unique(group LocalGroup) ! {
	for slot in 1 .. group.len {
		a, b := group[slot - 1], group[slot]
		if a.local.scope != b.local.scope { continue }
		if r.selected(a.id) || r.selected(b.id) {
			return error('rename would duplicate a local declaration')
		}
	}
}
