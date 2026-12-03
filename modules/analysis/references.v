module analysis

import modules.sequence { partition_point, sort_unique }
import modules.lexer { Identifier }
import modules.hir { Occurrence, Origin, SymbolId }
import modules.vfs { FileId }
import modules.resolve { BindingSites, NameQuery, World }

struct ReferenceMemo {
	symbol  SymbolId
	found   References
	pending []FileId
}

struct ReferenceSearch {
	symbol SymbolId
	name   string
mut:
	entries []Occurrence
}

fn (mut r ReferenceSearch) collect(source Source, world &World) {
	content := source.view.text.content
	if !Identifier.may_occur(content, r.name) { return }
	control := world.control
	surface := &source.index().surface
	mut covered := 0
	for slot in 0 .. surface.items.len {
		origin := surface.region_origin(slot) or { continue }
		region := origin.range
		if region.start < covered { continue }
		covered = region.end
		span := region.text(content)
		if !Identifier.may_occur(span, r.name) { continue }
		if r.name_only(origin, span) { continue }
		prepared, memo := source.prepare(region, control) or { continue }
		query := NameQuery{ source: prepared, name: r.name }
		sites := memo.value.candidates(query, world) or { continue }
		r.record(source.view.id, sites)
		if prepared.id == 0 { return }
	}
}

fn (r &ReferenceSearch) name_only(origin &Origin, text string) bool {
	if r.name == '' || origin.name_count != 1 { return false }
	name := origin.selection(.declaration, 0) or { return false }
	at := name.start - origin.range.start
	if name.end - name.start != r.name.len { return false }
	if text.index_after_(r.name, 0) != at { return false }
	return text.index_after_(r.name, at + r.name.len) < 0
}

fn (mut r ReferenceSearch) record(file FileId, names BindingSites) {
	for slot in 0 .. names.len() {
		site := names.at(slot)
		if site.id.symbol != r.symbol { continue }
		r.entries << Occurrence{file, site.selection, site.id.kind}
	}
}

fn (d Declaration) reference_files(w &World) []FileId {
	file := d.symbol.owner.file
	return if d.item.module_local() { w.file_ids(file) } else { w.consumers(file) }
}

@[noinit]
pub struct References {
pub:
	items []Occurrence
}

pub struct ReferenceFiles {
	items []Occurrence
mut:
	at int
}

pub fn (r References) by_file() ReferenceFiles {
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

pub fn (r References) in_file(file FileId) References {
	first := partition_point(r.items, file,
		fn (entry Occurrence, id FileId) bool { return entry.file < id })
	end := partition_point(r.items, file,
		fn (entry Occurrence, id FileId) bool { return entry.file <= id })
	return References{r.items[first..end]}
}

fn References.new(mut entries []Occurrence) References {
	sort_unique(mut entries)
	return References{entries}
}
