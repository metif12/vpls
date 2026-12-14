module hir

@[noinit]
pub struct HeaderFragment {
pub:
	owner      ItemId     @[required]
	references HeaderRefs @[required]
}

@[heap; noinit]
pub struct Region {
pub:
	id        BodyId
	index     &Index @[required]
	fragments []HeaderFragment
	bodies    []&Body
}

pub fn (s &Region) slots() (int, int) {
	if s.id == 0 { return 0, s.index.surface.items.len }
	start := int(s.id) - 1
	region := s.index.surface.origins[start].range
	end := s.index.surface.first_at(region.end)
	return start, end
}

pub fn (s &Region) region() ?Span {
	if s.id == 0 { return none }
	return s.index.surface.origins[int(s.id) - 1].range
}

pub fn (s &Region) enclosing(range Span) ?&Body {
	for body in s.bodies {
		if range.start < body.range.start { continue }
		if range.end <= body.range.end { return body }
	}
	return none
}

pub fn (s &Region) local(symbol SymbolId) ?LocalSource {
	if symbol.kind != .local {
		return none
	}
	body := Body.at(s.bodies, symbol.owner)?
	if symbol.slot < 0 || symbol.slot >= body.locals.len {
		return none
	}
	return LocalSource{body, LocalId{symbol.slot}}
}

pub type BodyRanges = []Span

pub fn (mut r BodyRanges) covers(offset int) bool {
	for r.len > 0 {
		body := r.last()
		if offset < body.end { return offset >= body.start }
		r.delete_last()
	}
	return false
}

pub interface DeclarationVisitor {
mut:
	visit(header DeclarationHeader, owner ItemId) !
}

struct RegionBuilder {
	previous map[int]&Body
mut:
	work      &BodyLowering
	covered   BodyRanges
	bodies    []&Body
	fragments []HeaderFragment
}

fn (mut s RegionBuilder) visit(header DeclarationHeader, owner ItemId) ! {
	refs := HeaderRefs.lower(header)
	if refs.sites.len > 0 { s.fragments << HeaderFragment{owner, refs} }
	node := header.syntax
	if s.covered.covers(node.start) { return }
	body := s.previous[owner.ordinal] or {
		s.work.body(node, owner) or { return }
	}
	s.bodies << body
	s.covered << body.range
}
