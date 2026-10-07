module hir

@[noinit]
pub struct ScopeId {
	index int @[required]
}

@[noinit]
pub struct LocalId {
	index int @[required]
}

pub fn (a LocalId) < (b LocalId) bool {
	return a.index < b.index
}

@[noinit]
pub struct ReferenceId {
	index int @[required]
}

pub enum LocalKind as u8 {
	parameter
	receiver
	variable
	iterator
	receive
	reflection
	type_name
	type_parameter
	guard
	capture
	implicit
}

@[noinit]
pub struct Local {
pub:
	name    string
	scope   ScopeId
	visible int
	kind    LocalKind
}

@[noinit]
pub struct Reference {
pub:
	name     string
	scope    ScopeId
	kind     ReferenceKind
	receiver ?ValueOrigin
}

pub fn (l Local) precedes(reference ReferenceId) bool {
	return l.visible <= reference.index
}

pub enum ReferenceKind as u8 {
	value
	callee
	type_name
	signature_type
	capture
	field
	layout_field
}

@[heap; noinit]
pub struct Body {
	scopes      []LexicalScope @[required]
	projections []ValueUse
	annotations []TypeAnnotation
pub:
	locals     []Local
	references []Reference
	captures   LocalMap[ReferenceId]
	types      LocalMap[ValueOrigin]
}

pub fn (b &Body) local(id LocalId) Local {
	return b.locals[id.index]
}

pub fn (b &Body) reference(id ReferenceId) Reference {
	return b.references[id.index]
}

pub fn (b &Body) contains(outer ScopeId, inner ScopeId) bool {
	parent := b.scopes[outer.index]
	child := b.scopes[inner.index]
	return parent.start <= child.start && child.start < parent.end
}

@[noinit]
pub struct ScopeOrder {
	index int @[required]
}

pub fn (a ScopeOrder) < (b ScopeOrder) bool {
	return a.index < b.index
}

pub fn (b &Body) scope_order(scope ScopeId) ScopeOrder {
	return ScopeOrder{b.scopes[scope.index].start}
}

pub enum Visibility as u8 {
	hidden
	visible
	boundary
}

pub fn (b &Body) visibility(local LocalId,
	reference ReferenceId) Visibility {
	binding := b.local(local)
	if !binding.precedes(reference) {
		return .hidden
	}
	scope := b.reference(reference).scope
	boundary := b.scopes[scope.index].boundary
	type_binding := binding.kind in [.type_name, .type_parameter]
	inside := type_binding || b.contains(boundary, binding.scope)
	target := if inside { scope } else { boundary }
	return match true {
		!b.contains(binding.scope, target) { .hidden }
		inside { .visible }
		else { .boundary }
	}
}

@[noinit]
pub struct ReferenceIterator {
	end int
mut:
	next int
}

pub fn (b &Body) uses() ReferenceIterator {
	return ReferenceIterator{ end: b.references.len }
}

pub fn (mut i ReferenceIterator) next() ?ReferenceId {
	if i.next == i.end {
		return none
	}
	id := ReferenceId{i.next}
	i.next++
	return id
}

@[noinit]
pub struct LocalIterator {
	body &Body
mut:
	next int
}

pub fn (b &Body) declarations() LocalIterator {
	return LocalIterator{ body: b }
}

pub fn (mut i LocalIterator) next() ?LocalId {
	if i.next == i.body.locals.len {
		return none
	}
	id := LocalId{i.next}
	i.next++
	return id
}

pub struct NameSite[T] {
pub:
	id        T    @[required]
	selection Span @[required]
}

pub fn NameSite.at[T](sites []NameSite[T], offset int) ?NameSite[T] {
	mut start := 0
	mut end := sites.len
	for start < end {
		middle := start + (end - start) / 2
		past := sites[middle].selection.end <= offset
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	if start == sites.len {
		return none
	}
	site := sites[start]
	return if offset < site.selection.start { none } else { site }
}

struct LocalOrigin {
	selection Span
	signature Span
}

@[noinit]
pub struct BodySource {
	definitions LocalMap[LocalOrigin] @[required]
pub:
	owner      ItemId
	range      Span
	body       &Body
	locals     []NameSite[LocalId]
	references []NameSite[ReferenceId]
}

pub fn (s &BodySource) selection(id LocalId) ?Span {
	return s.definitions.get(id)?.selection
}
