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
		if left.scope != right.scope {
			return left.scope.index - right.scope.index
		}
		return a.id.index - b.id.index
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
	if group.len == 0 { return none }
	mut scope := s.scope
	if group.len == 1 {
		key := group[0]
		if key.local.visible > s.at { return none }
		if !s.body.contains(key.local.scope, scope) { return none }
		return LocalEntry{key.id, false}
	}
	for scope.index >= group[0].local.scope.index {
		point := [scope.index, s.at]!
		end := partition_point(group, point, ScopedLocal.visible_before)
		key := group[end - 1] or { return none }
		if key.local.scope == scope {
			duplicate := end > 1 && group[end - 2].local.scope == scope
			return LocalEntry{key.id, duplicate}
		}
		if scope == root_scope { break }
		scope = s.body.scopes[scope.index - 1].parent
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
	rename.unique(body)!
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
	body := r.body
	mut locals := body.locals.clone()
	for id in body.declarations() {
		if !r.selected(id) { continue }
		locals[id.index] = Local{ ...locals[id.index], name: name.name }
	}
	changed := &Body{ ...body, locals: locals, names: LocalNames.from(locals) }
	r.unique(changed)!
	for id in body.uses() {
		reference := body.reference(id)
		if !reference.unqualified() {
			continue
		}
		before := r.body.names_at(id).visible(reference.name)
		selected := if entry := before { r.selected(entry.id) } else { false }
		key := if selected { name.name } else { reference.name }
		after := changed.names_at(id).visible(key)
		if before == after {
			continue
		}
		return error('rename would change name resolution')
	}
}

fn (r &LocalRename) selected(id LocalId) bool {
	original := r.body.original(id) or { return false }
	return original == r.target
}

fn (r &LocalRename) unique(body &Body) ! {
	name := body.local(r.target).name
	group := body.names.group(name)
	for slot in 1 .. group.len {
		a, b := group[slot - 1], group[slot]
		if a.local.scope != b.local.scope { continue }
		if r.selected(a.id) || r.selected(b.id) {
			return error('rename would duplicate a local declaration')
		}
	}
}
