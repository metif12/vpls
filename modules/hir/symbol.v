module hir

import modules.vfs { FileId }
import modules.task { Control }
import modules.sequence { deduplicate }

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

@[noinit]
pub struct LocalSource {
pub:
	source &Body   @[required]
	id     LocalId @[required]
}

pub fn (site LocalSource) at(range Span) ?LocalMatch {
	selection := site.source.local_sites.selection(site.id)?
	symbol := site.id.symbol(site.source.owner)
	target := DefinitionTarget{selection, symbol, selection}
	return LocalMatch{site, DefinitionLink{range, target}}
}

pub fn (site LocalSource) occurrences(control Control) !([]Span, bool) {
	body := site.source
	declaration := body.local_sites.selection(site.id) or {
		return error('missing local declaration')
	}
	name := body.local(site.id).name
	mut ranges := [declaration]
	mut complete := true
	for id in body.uses() {
		if control.checkpoint(id.index) {
			return error('request cancelled')
		}
		use := body.reference(id)
		if use.receiver >= 0 || use.name != name { continue }
		selection := body.reference_sites.selection(id) or { continue }
		resolved := body.resolve(id) or {
			complete = false
			continue
		}
		original := body.original(resolved) or { continue }
		if original == site.id { ranges << selection }
	}
	ranges.sort(a.start < b.start)
	deduplicate(mut ranges)
	return ranges, complete
}

pub struct LocalMatch {
pub:
	site LocalSource    @[required]
	link DefinitionLink @[required]
}

pub fn (m LocalMatch) presentation() Presentation {
	site := m.site
	selection := m.link.target.selection
	signature := site.source.signatures.get(site.id) or { selection }
	local := site.source.local(site.id)
	return Presentation{
		prefix:    local.kind.label()
		signature: signature
	}
}

@[noinit]
pub struct Presentation {
pub:
	prefix        string
	signature     Span
	documentation Span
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

pub enum OccurrenceKind as u8 {
	reference
	declaration
}

pub struct SymbolReference {
pub:
	symbol SymbolId @[required]
	kind   OccurrenceKind
}

pub fn (target DefinitionTarget) binding(selection Span,
	file FileId) NameSite[SymbolReference] {
	declaration := target.symbol.owner.file == file
		&& target.selection == selection
	kind := if declaration { OccurrenceKind.declaration } else { .reference }
	id := SymbolReference{target.symbol, kind}
	return NameSite[SymbolReference]{id, selection}
}
