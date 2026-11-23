module analysis

import modules.sequence { partition_point, deduplicate }
import modules.lexer { Identifier }
import modules.ast { DeclarationKind }
import modules.hir { Index, OccurrenceKind, Origin, Span, SymbolId }
import modules.vfs { FileId }
import modules.resolve { BindingSites, NameQuery }

pub struct Reference {
pub:
	file  FileId
	range Span
	kind  OccurrenceKind
}

fn Reference.compare(left &Reference, right &Reference) int {
	if left.file != right.file {
		return if left.file < right.file { -1 } else { 1 }
	}
	if left.range.start != right.range.start {
		return left.range.start - right.range.start
	}
	if left.range.end != right.range.end {
		return left.range.end - right.range.end
	}
	return int(left.kind) - int(right.kind)
}

struct ReferenceMemo {
	symbol  SymbolId
	found   References
	pending []FileId
}

struct ReferenceSearch {
	symbol SymbolId
	name   string
mut:
	entries []Reference
}

fn (mut r ReferenceSearch) collect(mut project Project, source Source) {
	if !Identifier.may_occur(source.view.text.content, r.name) {
		return
	}
	control := project.world.control
	index := source.index()
	mut covered := 0
	for slot, item in index.surface.items {
		origin := index.surface.origins[slot]
		region := origin.range
		if region.start < covered {
			continue
		}
		if DeclarationKind.from(item.kind) == none {
			continue
		}
		covered = region.end
		content := source.view.text.content
		span := content.substr_unsafe(region.start, region.end)
		if !Identifier.may_occur(span, r.name) {
			continue
		}
		if r.name_only(index, slot, origin, span) { continue }
		prepared, memo := source.prepare(region, control) or { continue }
		query := NameQuery{ source: prepared, name: r.name }
		sites := memo.value.candidates(query, project.world) or { continue }
		r.record(source.view.id, sites)
		covered = prepared.region() or { Span{0, content.len} }.end
	}
}

fn (mut r ReferenceSearch) name_only(index &Index, slot int,
	origin Origin, text string) bool {
	if r.name == '' || origin.name_count != 1 { return false }
	name := origin.selection(.declaration, 0) or { return false }
	at := name.start - origin.range.start
	if name.end - name.start != r.name.len { return false }
	if text.index_after_(r.name, 0) != at { return false }
	if text.index_after_(r.name, at + r.name.len) >= 0 { return false }
	if index.id(slot) == r.symbol.owner && r.symbol.slot == 0 {
		r.entries << Reference{index.file, name, .declaration}
	}
	return true
}

fn (mut r ReferenceSearch) record(file FileId, names BindingSites) {
	for slot in 0 .. names.len() {
		site := names.at(slot)
		if site.id.symbol != r.symbol { continue }
		r.entries << Reference{file, site.selection, site.id.kind}
	}
}

@[noinit]
pub struct References {
pub:
	items []Reference
}

pub fn (r References) in_file(file FileId) References {
	first := partition_point(r.items, file,
		fn (entry Reference, id FileId) bool { return entry.file < id })
	end := partition_point(r.items, file,
		fn (entry Reference, id FileId) bool { return entry.file <= id })
	return References{r.items[first..end]}
}

fn References.new(mut entries []Reference) References {
	entries.sort_with_compare(Reference.compare)
	deduplicate(mut entries)
	return References{entries}
}
