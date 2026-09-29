module hir

@[noinit]
pub struct ScopeId {
	index int @[required]
}

@[noinit]
pub struct LocalId {
	index int @[required]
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
	type_name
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
	name  string
	scope ScopeId
}

@[heap; noinit]
pub struct Body {
	scope_ends []int @[required]
pub:
	locals     []Local
	references []Reference
}

pub fn (b &Body) local(id LocalId) Local {
	return b.locals[id.index]
}

pub fn (b &Body) reference(id ReferenceId) Reference {
	return b.references[id.index]
}

pub fn (b &Body) contains(outer ScopeId, inner ScopeId) bool {
	end := b.scope_ends[outer.index]
	return outer.index <= inner.index && inner.index < end
}

pub fn (b &Body) visible(local LocalId, reference ReferenceId) bool {
	binding := b.local(local)
	if binding.visible > reference.index {
		return false
	}
	return b.contains(binding.scope, b.reference(reference).scope)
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

@[noinit]
pub struct NameSite[T] {
pub:
	id        T
	selection Span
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

@[noinit]
pub struct BodySource {
	definitions []Span @[required]
pub:
	owner      ItemId
	range      Span
	body       &Body
	locals     []NameSite[LocalId]
	references []NameSite[ReferenceId]
}

pub fn (s &BodySource) selection(id LocalId) Span {
	return s.definitions[id.index]
}
