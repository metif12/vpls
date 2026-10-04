module analysis

import modules.hir { Span, SymbolId }
import modules.resolve { SourceBindings }
import modules.vfs { FileId }

pub enum ReferenceKind as u8 {
	declaration
	reference
}

pub struct Reference {
pub:
	file  FileId
	range Span
	kind  ReferenceKind
}

@[noinit]
pub struct References {
	declarations []IndexedReference
	uses         []IndexedReference
}

fn ReferenceIndex.new(files map[FileId]ProjectSource) ReferenceIndex {
	mut count := 0
	for _, source in files {
		count += source.bindings.names.len()
	}
	mut entries := []IndexedReference{cap: count}
	for file, source in files {
		IndexedReference.collect(file, source.bindings, mut entries)
	}
	entries.sort_with_compare(IndexedReference.compare)
	mut end := 0
	for entry in entries {
		if end > 0 && entry == entries[end - 1] {
			continue
		}
		entries[end] = entry
		end++
	}
	entries.trim(end)
	return ReferenceIndex{entries}
}

pub fn (r References) len() int {
	return r.declarations.len + r.uses.len
}

pub fn (r References) get(index int) Reference {
	if index < r.declarations.len {
		return r.declarations[index].reference
	}
	return r.uses[index - r.declarations.len].reference
}

pub fn (r References) in_file(file FileId) References {
	declarations := IndexedReference.in_file(r.declarations, file)
	uses := IndexedReference.in_file(r.uses, file)
	return References{declarations, uses}
}

pub fn (p &Project) references(file FileId, offset int,
	include_declaration bool) References {
	link := p.definition(file, offset) or { return References{} }
	return p.occurrences.find(link.target.symbol, include_declaration)
}

struct IndexedReference {
	symbol    SymbolId
	reference Reference
}

fn IndexedReference.in_file(entries []IndexedReference,
	file FileId) []IndexedReference {
	mut start, mut end := 0, entries.len
	for start < end {
		middle := start + (end - start) / 2
		past := entries[middle].reference.file < file
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	first := start
	end = entries.len
	for start < end {
		middle := start + (end - start) / 2
		past := entries[middle].reference.file <= file
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	return entries[first..end]
}

fn IndexedReference.collect(file FileId, bindings SourceBindings,
	mut entries []IndexedReference) {
	names := bindings.names
	for slot in 0 .. names.len() {
		site := names[slot]
		local := site.id.symbol.owner.file == file
		kind := if local && site.selection == site.id.selection {
			ReferenceKind.declaration
		} else {
			ReferenceKind.reference
		}
		reference := Reference{file, site.selection, kind}
		entries << IndexedReference{site.id.symbol, reference}
	}
}

fn IndexedReference.compare(a &IndexedReference, b &IndexedReference) int {
	if a.symbol != b.symbol {
		return if a.symbol < b.symbol { -1 } else { 1 }
	}
	left, right := a.reference, b.reference
	if left.kind != right.kind {
		return int(left.kind) - int(right.kind)
	}
	if left.file != right.file {
		return if left.file < right.file { -1 } else { 1 }
	}
	if left.range.start != right.range.start {
		return left.range.start - right.range.start
	}
	return left.range.end - right.range.end
}

struct ReferenceIndex {
	entries []IndexedReference
}

fn (i &ReferenceIndex) find(symbol SymbolId, include bool) References {
	mut start, mut end := 0, i.entries.len
	for start < end {
		middle := start + (end - start) / 2
		past := i.entries[middle].symbol < symbol
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	first := start
	end = i.entries.len
	for start < end {
		middle := start + (end - start) / 2
		past := !(symbol < i.entries[middle].symbol)
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	mut split := first
	for split < end {
		if i.entries[split].reference.kind != .declaration {
			break
		}
		split++
	}
	declarations := if include {
		i.entries[first..split]
	} else {
		i.entries[first..first]
	}
	return References{declarations, i.entries[split..end]}
}
