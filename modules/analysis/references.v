module analysis

import modules.sequence { partition_point, sort_unique }
import modules.lexer { Identifier }
import modules.hir { Occurrence, Span, SymbolId }
import modules.vfs { FileId }
import modules.resolve { BindingSites, World }

struct ReferenceMemo {
	symbol  SymbolId
	found   References
	pending map[FileId]bool
}

struct ReferenceSearch {
	symbol SymbolId
	name   string
mut:
	entries []Occurrence
}

fn (mut r ReferenceSearch) collect(source Source, world &World) {
	content := source.view.text.content
	name := r.name
	control := world.control
	parsed := source.queries.parsed() or { source.queries.syntax }
	root := parsed.tree.root()
	mut walk := root.walk()
	mut from := 0
	for from < content.len {
		at := Identifier.find(content, name, from) or { return }
		if control.checkpoint(0) { return }
		index := source.index()
		id := index.body_at_or_after(at) or { return }
		origin := &index.surface.origins[int(id) - 1]
		region := origin.range
		from = region.start
		if at < from { continue }
		point := Span{at, at + name.len}
		if origin.is_sole_name(point) {
			from = point.end
			continue
		}
		from = region.end
		ready := source.queries.prepared(id) or {
			node := index.surface.region_node(id, mut walk) or { root }
			expanded := source.expand(node, control) or { continue }
			source.lower(expanded, control) or { continue }
		}
		sites := ready.candidates(name, world) or { continue }
		r.record(source.view.id, sites)
		if ready.region.id == 0 { return }
	}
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
