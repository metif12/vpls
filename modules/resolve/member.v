module resolve

import arrays
import modules.sequence { sort_unique }
import modules.ast { DeclarationKind }
import modules.hir { Candidate, Candidates, ReferenceKind, SymbolId }

struct BoundDefinition {
	Definition
	arguments ?&Substitution
}

struct MemberSelection {
	fit    TypeMatch
	member ?BoundDefinition
}

const uncertain_member = MemberSelection{ fit: .unknown }

fn (a MemberSelection) merge(b MemberSelection) MemberSelection {
	if a.fit != b.fit { return if int(a.fit) > int(b.fit) { a } else { b } }
	left := a.member or { return a }
	right := b.member or { return b }
	if left.id == right.id { return a }
	return MemberSelection{ fit: a.fit }
}

enum MemberAccess as u8 {
	selector
	type_value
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
	if role.enum_shorthand() {
		if owner != .enumeration { return none }
		return MemberUse{.selector, value, value}
	}
	if role == .type_name && value != .variant { return none }
	if instance && role in [.field, .layout_field] { return none }
	if !instance && role == .value {
		return MemberUse{.type_value, value, call}
	}
	return match role {
		.value, .discarded, .write { MemberUse{.selector, value, call} }
		.callee { MemberUse{.selector, call, value} }
		.type_name { MemberUse{.selector, value, value} }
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

struct ReceiverMatch {
	rank     TypeMatch = .exact
	bindings ?&Substitution
}

struct MemberQuery {
	kind      DeclarationKind
	access    MemberAccess
	module_id int
	name      string
	arguments ?&Substitution
}

fn (q &MemberQuery) bind(w &World, entry &NamedDefinition) ?ReceiverMatch {
	interface_method := entry.kind == .method && entry.modifiers.has(.scoped)
	if interface_method || entry.kind in [.field, .variant] {
		return ReceiverMatch{ bindings: q.arguments }
	}
	if !entry.modifiers.has(.parameterized) { return ReceiverMatch{} }
	actual := q.arguments?
	owner := entry.id.owner
	env := w.type_scope(owner, none, .receiver)?
	item := env.context.item()
	params := item.parameters?
	mut inference := CallInference.start(env, params, none)
	template := item.method?.receiver
	rank := inference.match_arguments(template.arguments, actual.types)
	if rank == .mismatch { return none }
	if rank == .unknown { return ReceiverMatch{ rank: rank } }
	checked := env.substitute(inference.bindings, params)?
	return ReceiverMatch{rank, checked}
}

fn (q MemberQuery) search(w &World, start int,
	reach MemberReach) MemberSelection {
	mut slot := start
	mut active := q
	for {
		group := w.scope_names(slot) or { return uncertain_member }
		found := group.select(active, w)
		if found.fit != .mismatch || reach == .direct { return found }
		base := group.base or { break }
		slot = base.slot
		active = MemberQuery{ ...q, arguments: base.arguments }
	}
	if reach != .promoted { return MemberSelection{} }
	mut members := w.facts.members
	if members.scopes[slot].embedding == none { return MemberSelection{} }
	mode := if q.kind == .method { Promotion.methods } else { .fields }
	slots := members.promoted(slot, mode, w.control) or {
		return uncertain_member
	}
	depth := if q.kind == .method { MemberReach.direct } else { .aliases }
	inherited := MemberQuery{ ...q, arguments: none }
	mut selected := MemberSelection{}
	for i, parent in slots {
		if w.control.checkpoint(i) { return uncertain_member }
		selected = selected.merge(inherited.search(w, parent, depth))
	}
	return selected
}

struct ContainerQuery {
	MemberQuery
	actual ValueType
}

fn (q &ContainerQuery) bind(w &World, entry &NamedDefinition) ?ReceiverMatch {
	actual := q.actual
	unknown := ReceiverMatch{ rank: .unknown }
	env := w.type_scope(entry.id.owner, none, .template) or { return unknown }
	method := env.context.item().method or { return unknown }
	shape := method.receiver.shape.dereferenced()
	head := actual.shape
	if head.head() != shape.head() { return none }
	want := env.instantiate(method.receiver) or { return unknown }
	fit := head.strip(shape)?
	if fit.remainder.head() != .nominal { return none }
	if !fit.known || actual.head is SymbolId { return unknown }
	base := ValueType{ ...want, shape: shape }
	if base.same(actual) { return ReceiverMatch{} }
	return if base.head == actual.head { unknown } else { none }
}

@[noinit]
struct MemberLookup {
	MemberUse
	world     &World
	root      int
	module_id int
	arguments ?&Substitution
	reach     MemberReach
	base      ?ValueType
}

fn (s FileScope) members(r MemberReceiver,
	role ReferenceKind) ?MemberLookup {
	w := s.world
	mut typ := match r {
		ValueType { r }
		TypeReceiver { r.ValueType }
		else { return none }
	}
	head := typ.head
	open := head is SymbolId && typ.shape.dereferenced().head() == .nominal
	if open {
		typ = w.bound(head as SymbolId)?
	}
	instance := r is ValueType
	owner := s.member_owner(typ, instance)?
	use := MemberUse.from(role, owner.kind, instance)?
	mut base := w.representation(typ, .receiver)
	if use.access in [.initializer, .layout] {
		aggregate := s.member_owner(base?, true)?
		if aggregate.kind != .aggregate { return none }
	}
	root := w.member_scope(owner.owner)?
	promote := instance || role == .field
	reach := if promote { MemberReach.promoted } else { .aliases }
	if open { base = none }
	return MemberLookup{use, w, root, s.module, typ.arguments, reach, base}
}

fn (s FileScope) member_owner(typ ValueType, instance bool) ?Nominal {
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
	w := s.world
	builtin := w.imports.bindings[s.module]['builtin'] or { return none }
	found := w.symbols(builtin)?.resolve(name, true)
	if found !is Definition || found.kind != .structure { return none }
	return Nominal.from(found)
}

fn (w &World) member_at(source &hir.Region, offset int) ?MemberLookup {
	w.source_scope(source)?
	body := source.enclosing(hir.Span{offset, offset})?
	site := ReferenceCursor.at(body, offset)?
	binder := site.binder(w, CallEvidence{})?
	return binder.member(body.reference(site.id))
}

fn (m MemberLookup) enum_type(members hir.EnumMembers) ?ValueType {
	base := m.base?
	if base.nominal()?.kind != .enumeration { return none }
	for index, name in members.names {
		if m.world.control.checkpoint(index) { return none }
		m.find(.enum_member, name).member?
	}
	return base
}

fn (m MemberLookup) select(name string, offer_method bool) MemberSelection {
	first := m.find(m.primary, name)
	if first.member != none || m.primary == m.secondary { return first }
	allow_method := offer_method && m.secondary == .method
	if first.fit != .mismatch && !allow_method { return first }
	second := m.find(m.secondary, name)
	if m.access != .type_value || second.member != none { return second }
	if second.fit != .mismatch && !offer_method { return second }
	return m.find(.method, name)
}

fn (m &MemberLookup) find(kind DeclarationKind, name string) MemberSelection {
	key := kind.member_name(name)
	query := MemberQuery{kind, m.access, m.module_id, key, m.arguments}
	selected := query.search(m.world, m.root, m.reach)
	if selected.fit != .mismatch || kind != .method { return selected }
	actual := m.container() or { return selected }
	extensions := m.world.container_methods() or { return uncertain_member }
	method := ContainerQuery{query, actual}
	return extensions.select(method, m.world)
}

fn (m &MemberLookup) container() ?ValueType {
	if m.access != .selector || m.reach != .promoted { return none }
	typ := m.base?
	layer := typ.shape.head()
	return if layer in [.array, .fixed_array, .map] { typ } else { none }
}

fn (m &MemberLookup) missing(ref hir.Reference) ?MissingMember {
	name := ref.name
	if name == '' { return none }
	base := m.base?
	if head := base.nominal() {
		open := head.kind in [.sum_type, .interface_type]
		if open && base.shape.head() == .nominal { return none }
	}
	if ref.kind == .callee {
		if m.primary == .method && name in ['str', 'free'] { return none }
		if name in m.enum_methods() { return none }
	}
	w := m.world
	root := w.facts.members.scopes[m.root]
	file := w.scope(root.owner.file)?
	item := file.index.item(root.owner)?
	owner := item.names[0] or { return none }
	builtin := w.imports.bindings[m.module_id]['builtin'] or { -1 }
	erased := file.module == builtin && owner in ['array', 'map']
	if erased && m.container() == none {
		extensions := w.container_methods()?
		if extensions.contains(name) { return none }
	}
	return MissingMember{owner}
}

fn (m &MemberLookup) candidates(filter CompletionFilter) ?Candidates {
	w := m.world
	mut index := w.facts.members
	mut names := []string{}
	prefix := filter.prefix
	prefixes := [prefix, '@' + prefix]!
	root := m.collect_names(m.root, prefixes, mut names)?
	if m.reach == .promoted && index.scopes[root].embedding != none {
		slots := index.promoted(root, .names, w.control) or { []int{} }
		for slot in slots { m.collect_names(slot, prefixes, mut names)? }
	}
	if m.container() != none {
		extensions := w.container_methods()?
		extensions.collect(prefixes, mut names)
	}
	for name in m.enum_methods() {
		if name.starts_with(prefix) { names << name }
	}
	sort_unique(mut names)
	return filter.collect(names, m)
}

fn (m &MemberLookup) collect_names(start int, prefixes [2]string,
	mut names []string) ?int {
	mut slot := start
	for {
		group := m.world.scope_names(slot)?
		group.collect(prefixes, mut names)
		base := group.base or { break }
		slot = base.slot
	}
	return slot
}

const no_methods = []string{}
const enum_conversions = ['from', 'from_string']
const flag_conversions = arrays.concat(enum_conversions, 'zero')
const enum_methods = ['str']
const flag_methods = arrays.concat(enum_methods, 'all', 'clear', 'clear_all',
	'has', 'is_empty', 'set', 'set_all', 'toggle')

fn (m &MemberLookup) enum_methods() []string {
	if m.primary == m.secondary { return no_methods }
	root := m.world.facts.members.scopes[m.root].Nominal
	if root.kind !in [.alias, .enumeration] { return no_methods }
	base := m.world.representation(root.value(), .receiver) or {
		return no_methods
	}
	if base.shape.head() != .nominal { return no_methods }
	head := base.nominal() or { return no_methods }
	if head.kind != .enumeration { return no_methods }
	file := m.world.scope(head.owner.file) or { return no_methods }
	item := file.index.item(head.owner) or { return no_methods }
	flags := item.modifiers.has(.flag_enum)
	if m.primary in [.enum_member, .function] {
		return if flags { flag_conversions } else { enum_conversions }
	}
	return if flags { flag_methods } else { enum_methods }
}

fn (m &MemberLookup) candidate(name string) ?Candidate {
	selected := m.select(name, true)
	if found := selected.member {
		if found.kind.member_name(name) != name { return none }
		return Candidate.declared(name, found.kind, found.id)
	}
	if selected.fit != .mismatch || name !in m.enum_methods() { return none }
	return Candidate{ name: name, kind: .method }
}
