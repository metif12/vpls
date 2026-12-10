module hir

import modules.vfs { FileId }
import modules.task { Control }
import modules.sequence { partition_point, sort_unique }

pub enum SymbolKind as u8 {
	declaration
	parameter
	local
}

@[noinit]
pub struct SymbolId {
pub:
	kind  SymbolKind
	slot  int
	owner ItemId @[required]
}

pub enum OccurrenceKind as u8 {
	reference
	call
	declaration
	modification
}

pub struct SymbolReference {
pub:
	symbol  SymbolId @[required]
	kind    OccurrenceKind
	mutable bool
}

pub fn (id SymbolId) occurrence(body &Body, kind OccurrenceKind) ?SymbolReference {
	if id.kind != .local { return SymbolReference{ symbol: id, kind: kind } }
	local := LocalId{id.slot}
	binding := body.local(local)
	original := body.original(local)?
	return SymbolReference{original.symbol(body.owner), kind, binding.mutable}
}

pub struct Occurrence {
pub:
	file  FileId
	range Span
	kind  OccurrenceKind
}

pub fn (a Occurrence) < (other Occurrence) bool {
	if a.file != other.file { return a.file < other.file }
	left, right := a.range, other.range
	if left.start != right.start { return left.start < right.start }
	if left.end != right.end { return left.end < right.end }
	return int(a.kind) < int(other.kind)
}

@[noinit]
pub struct Occurrences {
pub:
	items []Occurrence
}

pub const no_occurrences = Occurrences{}

pub fn Occurrences.sorted(mut items []Occurrence) Occurrences {
	sort_unique(mut items)
	return Occurrences{items}
}

pub struct ReferenceFiles {
	items []Occurrence
mut:
	at int
}

pub fn (r Occurrences) by_file() ReferenceFiles {
	return ReferenceFiles{ items: r.items }
}

pub fn (mut f ReferenceFiles) next() ?[]Occurrence {
	start := f.at
	first := f.items[start] or { return none }
	f.at++
	for f.at < f.items.len {
		if f.items[f.at].file != first.file { break }
		f.at++
	}
	return f.items[start..f.at]
}

pub fn (r Occurrences) in_file(scope ?FileId) Occurrences {
	file := scope or { return r }
	first := partition_point(r.items, file,
		fn (entry Occurrence, id FileId) bool { return entry.file < id })
	end := partition_point(r.items, file,
		fn (entry Occurrence, id FileId) bool { return entry.file <= id })
	return Occurrences{r.items[first..end]}
}

@[noinit]
pub struct LocalOccurrences {
	Occurrences
	incomplete bool
}

fn (o LocalOccurrences) rename_ranges() ![]Span {
	if o.incomplete { return error('unresolved use of the local name') }
	mut ranges := []Span{cap: o.items.len}
	mut end := 0
	for item in o.items {
		if item.range.start < end {
			return error('overlapping rename occurrences')
		}
		ranges << item.range
		end = item.range.end
	}
	return ranges
}

@[noinit]
pub struct LocalSource {
pub:
	source &Body   @[required]
	id     LocalId @[required]
}

pub fn (site LocalSource) has_explicit_type() bool {
	kind := site.source.local(site.id).kind
	return kind in [.parameter, .receiver, .type_parameter]
}

pub fn (site LocalSource) at(range Span) ?LocalMatch {
	selection := site.source.local_sites.selection(site.id)?
	symbol := site.id.symbol(site.source.owner)
	target := DefinitionTarget{selection, symbol, selection}
	return LocalMatch{site, DefinitionLink{range, target}}
}

pub fn (site LocalSource) occurrences(control Control) !LocalOccurrences {
	body := site.source
	declaration := body.local_sites.selection(site.id) or {
		return error('missing local declaration')
	}
	name := body.local(site.id).name
	file := body.owner.file
	mut items := [Occurrence{file, declaration, .declaration}]
	mut incomplete := false
	for slot, reference in body.reference_sites.ordered {
		control.poll(slot)!
		id := reference.id
		use := body.reference(id)
		if !use.unqualified() || use.name != name { continue }
		resolved := body.resolve(id) or {
			incomplete = true
			continue
		}
		original := body.original(resolved) or { continue }
		if original != site.id { continue }
		items << Occurrence{file, reference.selection, use.occurrence(body)}
	}
	return LocalOccurrences{Occurrences.sorted(mut items), incomplete}
}

pub struct LocalMatch {
pub:
	site LocalSource    @[required]
	link DefinitionLink @[required]
}

pub fn (m LocalMatch) signature(content string) string {
	site := m.site
	span := site.source.signatures.get(site.id) or { m.link.target.selection }
	kind := site.source.local(site.id).kind.label()
	return '${kind} ${span.text(content)}'
}

fn (kind LocalKind) label() string {
	return match kind {
		.receive { 'receive binding' }
		.reflection { 'reflection binding' }
		.type_name { 'local type' }
		.type_parameter { 'type parameter' }
		.guard { 'guard binding' }
		.implicit { 'implicit binding' }
		else { kind.str() }
	}
}

pub struct DefinitionLink {
pub:
	source Span             @[required]
	target DefinitionTarget @[required]
}

pub struct DefinitionTarget {
pub:
	range     Span     @[required]
	symbol    SymbolId @[required]
	selection Span     @[required]
}

pub fn (target DefinitionTarget) binding(selection Span,
	file FileId) NameSite[SymbolReference] {
	declaration := target.symbol.owner.file == file
		&& target.selection == selection
	kind := if declaration { OccurrenceKind.declaration } else { .reference }
	id := SymbolReference{ symbol: target.symbol, kind: kind }
	return NameSite[SymbolReference]{id, selection}
}
