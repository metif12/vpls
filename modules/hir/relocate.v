module hir

pub fn (s &FileSource) relocated(index &Index, delta int) ?FileSource {
	if s.index.file != index.file { return none }
	mut owner := ?ItemSlot(none)
	if slot := s.owner {
		id := s.index.ids[int(slot)]
		current := index.slots[id.serial] or { return none }
		before := s.index.surface.origins[int(slot)].range
		after := index.surface.origins[current].range
		if before.shifted(delta) != after { return none }
		owner = ItemSlot(current)
	}
	for body in s.bodies {
		item := body.owner
		before := s.index.origin(item)?
		after := index.origin(item)?
		if before.range.shifted(delta) != after.range {
			return none
		}
	}
	for fragment in s.fragments {
		item := fragment.owner
		before := s.index.origin(item)?
		after := index.origin(item)?
		if before.range.shifted(delta) != after.range {
			return none
		}
	}
	if delta == 0 {
		return FileSource{ ...s, index: index, owner: owner }
	}
	mut locations := []TypeLocation{cap: s.locations.len}
	for location in s.locations {
		selection := location.selection.shifted(delta)
		locations << TypeLocation{selection, location.fragment}
	}
	mut fragments := []TypeFragment{cap: s.fragments.len}
	for fragment in s.fragments {
		refs := fragment.references.relocated(delta)
		fragments << TypeFragment{fragment.owner, refs}
	}
	return FileSource{
		index:     index
		owner:     owner
		locations: locations
		fragments: fragments
		bodies:    s.bodies.map(it.relocated(delta))
	}
}

pub fn (s &FileSource) displacement(previous &FileSource) ?int {
	if s.index.file != previous.index.file { return none }
	owner_state_changed := (s.owner == none) != (previous.owner == none)
	if owner_state_changed { return none }
	if slot := s.owner {
		old := previous.owner?
		owner := s.index.ids[int(slot)]
		if owner != previous.index.ids[int(old)] { return none }
	}
	if s.bodies.len != previous.bodies.len { return none }
	if s.fragments.len != previous.fragments.len { return none }
	for slot, body in s.bodies {
		before := previous.bodies[slot]
		if body.owner != before.owner {
			return none
		}
		if voidptr(body.body) != voidptr(before.body) {
			return none
		}
	}
	for slot, fragment in s.fragments {
		before := previous.fragments[slot]
		if fragment.owner != before.owner {
			return none
		}
		unchanged := fragment.references.same_facts(before.references)
		if !unchanged { return none }
	}
	if s.bodies.len > 0 {
		return s.bodies[0].range.start - previous.bodies[0].range.start
	}
	if s.fragments.len == 0 { return 0 }
	current := s.fragments[0].references.names[0].selection
	before := previous.fragments[0].references.names[0].selection
	return current.start - before.start
}

fn NameSite.shifted[T](sites []NameSite[T], delta int) []NameSite[T] {
	mut shifted := []NameSite[T]{cap: sites.len}
	for site in sites {
		shifted << NameSite[T]{site.id, site.selection.shifted(delta)}
	}
	return shifted
}

fn (s BodySource) relocated(delta int) BodySource {
	mut origins := []LocalOrigin{cap: s.definitions.values.len}
	for origin in s.definitions.values {
		selection := origin.selection.shifted(delta)
		signature := origin.signature.shifted(delta)
		origins << LocalOrigin{selection, signature}
	}
	return BodySource{
		...s
		definitions: LocalMap[LocalOrigin]{s.definitions.ids, origins}
		range:       s.range.shifted(delta)
		locals:      NameSite.shifted(s.locals, delta)
		references:  NameSite.shifted(s.references, delta)
	}
}

fn (r TypeRefs) relocated(delta int) TypeRefs {
	mut names := []TypeName{cap: r.names.len}
	for name in r.names {
		names << TypeName{name.reference, name.selection.shifted(delta)}
	}
	return TypeRefs{
		...r
		origins: r.origins.map(it.shifted(delta))
		names:   names
	}
}
