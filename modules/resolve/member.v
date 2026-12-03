module resolve

import modules.sequence { sort_unique }
import modules.ast { DeclarationKind }
import modules.hir { Candidate, Candidates, ReferenceKind }

struct BoundDefinition {
	Definition
	arguments ?&Substitution
}

struct MemberSelection {
	matched bool
	fit     TypeMatch
	member  ?BoundDefinition
}

fn (a MemberSelection) merge(b MemberSelection) MemberSelection {
	if !b.matched { return a }
	if !a.matched { return b }
	if a.fit != b.fit { return if int(a.fit) > int(b.fit) { a } else { b } }
	left := a.member or { return a }
	right := b.member or { return b }
	if left.id == right.id { return a }
	return MemberSelection{ matched: true, fit: a.fit }
}

enum MemberAccess as u8 {
	selector
	initializer
	layout
	contract
}

struct MemberUse {
	access    MemberAccess
	primary   DeclarationKind
	secondary DeclarationKind
}

fn MemberUse.from(role ReferenceKind, owner NominalKind, instance bool) ?MemberUse {
	field := DeclarationKind.field
	value := match true {
		instance { field }
		owner == .sum_type { DeclarationKind.variant }
		else { DeclarationKind.enum_member }
	}
	call := if instance { DeclarationKind.method } else { .function }
	if role == .implicit_member && owner != .enumeration { return none }
	if role == .type_name && value != .variant { return none }
	if instance && role in [.field, .layout_field] { return none }
	unbound := !instance && role == .value
	if unbound && owner !in [.enumeration, .sum_type] {
		return MemberUse{.selector, .function, .method}
	}
	return match role {
		.value, .discarded, .write { MemberUse{.selector, value, call} }
		.callee { MemberUse{.selector, call, value} }
		.type_name, .implicit_member { MemberUse{.selector, value, value} }
		.field { MemberUse{.initializer, field, field} }
		.layout_field { MemberUse{.layout, field, field} }
		else { none }
	}
}

enum MemberReach {
	direct
	aliases
	promoted
}

struct MemberQuery {
	kind      DeclarationKind
	access    MemberAccess
	module_id int
	name      string
	arguments ?&Substitution
}

fn (q MemberQuery) search(w &World, start int,
	reach MemberReach) MemberSelection {
	unknown := MemberSelection{ matched: true }
	mut slot := start
	mut active := q
	for {
		group := w.scope_names(slot) or { return unknown }
		found := group.select(active, w)
		if found.matched || reach == .direct { return found }
		base := group.base or { break }
		slot = base.slot
		active = MemberQuery{ ...q, arguments: base.arguments }
	}
	if reach != .promoted { return MemberSelection{} }
	mut members := w.facts.members
	if members.scopes[slot].embedding == none { return MemberSelection{} }
	mode := if q.kind == .method { Promotion.methods } else { .fields }
	slots := members.promoted(slot, mode, w.control) or { return unknown }
	depth := if q.kind == .method { MemberReach.direct } else { .aliases }
	inherited := MemberQuery{ ...q, arguments: none }
	mut selected := MemberSelection{}
	for i, parent in slots {
		if w.control.checkpoint(i) { return unknown }
		selected = selected.merge(inherited.search(w, parent, depth))
	}
	return selected
}

@[noinit]
struct MemberLookup {
	MemberUse
	world     &World
	root      int
	module_id int
	arguments ?&Substitution
	reach     MemberReach
}

fn MemberLookup.from(r MemberReceiver, w &World,
	caller int, role ReferenceKind) ?MemberLookup {
	mut typ := match r {
		ValueType { r }
		TypeReceiver { r.ValueType }
		else { return none }
	}
	head := typ.head
	if head is TypeParameter && typ.shape.dereferenced().head() == .nominal {
		typ = w.bound(head)?
	}
	instance := r is ValueType
	owner := w.member_owner(typ, caller, instance)?
	use := MemberUse.from(role, owner.kind, instance)?
	if use.access in [.initializer, .layout] {
		base := w.representation(typ)?
		aggregate := w.member_owner(base, caller, true)?
		if aggregate.kind != .aggregate { return none }
	}
	root := w.member_scope(owner.owner)?
	promote := instance || role == .field
	reach := if promote { MemberReach.promoted } else { .aliases }
	return MemberLookup{use, w, root, caller, typ.arguments, reach}
}

fn (w &World) member_owner(typ ValueType, caller int, instance bool) ?Nominal {
	shape := typ.shape.dereferenced().head()
	head := typ.head
	if shape == .nominal && head is Nominal { return head }
	if !instance { return none }
	name := match shape {
		.nominal {
			if head is string { head } else { return none }
		}
		.array, .fixed_array { 'array' }
		.map { 'map' }
		else { return none }
	}
	builtin := w.imports.bindings[caller]['builtin'] or { return none }
	found := w.symbols(builtin).resolve(name, true)
	if found !is Definition || found.kind != .structure { return none }
	return Nominal.from(found)
}

fn (w &World) member_at(source &hir.Region, offset int) ?MemberLookup {
	w.source_scope(source)?
	body := source.enclosing(hir.Span{offset, offset})?
	site := ReferenceCursor.at(body, offset)?
	binder := site.binder(w)?
	return binder.member(site.id, body.reference(site.id))
}

fn (m MemberLookup) named(name string, offer_method bool) ?BoundDefinition {
	query := MemberQuery{m.primary, m.access, m.module_id, name, m.arguments}
	first := query.search(m.world, m.root, m.reach)
	if found := first.member { return found }
	if m.primary == m.secondary { return none }
	allow_method := offer_method && m.secondary == .method
	if first.matched && !allow_method { return none }
	next := MemberQuery{ ...query, kind: m.secondary }
	return next.search(m.world, m.root, m.reach).member
}

fn (m &MemberLookup) candidates(filter CompletionFilter) ?Candidates {
	w := m.world
	mut index := w.facts.members
	mut names := []string{}
	root := m.collect_names(m.root, filter.prefix, mut names)?
	if m.reach == .promoted && index.scopes[root].embedding != none {
		slots := index.promoted(root, .names, w.control) or { []int{} }
		for slot in slots { m.collect_names(slot, filter.prefix, mut names)? }
	}
	instance := m.access == .selector && m.primary in [.field, .method]
	flags := instance && w.scope_names(root)?.flags
	if flags { names << flag_methods.filter(it.starts_with(filter.prefix)) }
	sort_unique(mut names)
	return filter.collect(names, CompletionMembers{*m, flags})
}

fn (m &MemberLookup) collect_names(start int, prefix string,
	mut names []string) ?int {
	mut slot := start
	for {
		group := m.world.scope_names(slot)?
		group.collect(prefix, mut names)
		base := group.base or { break }
		slot = base.slot
	}
	return slot
}

struct CompletionMembers {
	MemberLookup
	flags bool
}

const flag_methods = [
	'all',
	'clear',
	'clear_all',
	'has',
	'is_empty',
	'set',
	'set_all',
	'toggle',
]!

fn (m &CompletionMembers) candidate(name string) ?Candidate {
	if found := m.named(name, true) { return found.candidate(name) }
	if m.flags && name in flag_methods { return Candidate{ name: name, kind: .method } }
	return none
}
