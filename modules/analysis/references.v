module analysis

import modules.lexer { Identifier }
import modules.hir { Span, SymbolId }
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

struct ReferenceMemo {
	symbol SymbolId
	found  References
}

@[noinit]
pub struct References {
	declarations []Reference
	uses         []Reference
}

pub fn (r References) len() int {
	return r.declarations.len + r.uses.len
}

pub fn (r References) get(index int) Reference {
	if index < r.declarations.len {
		return r.declarations[index]
	}
	return r.uses[index - r.declarations.len]
}

pub fn (r References) in_file(file FileId) References {
	declarations := Reference.in_file(r.declarations, file)
	uses := Reference.in_file(r.uses, file)
	return References{declarations, uses}
}

pub fn (mut p Project) references(file FileId, offset int,
	include_declaration bool) References {
	bound := p.query(file, offset) or { return References{} }
	link := bound.definition_at(offset) or { return References{} }
	found := p.references_to(link.target.symbol, bound)
	if include_declaration { return found }
	declarations := found.declarations[..0]
	return References{declarations, found.uses}
}

fn (mut p Project) references_to(symbol SymbolId,
	bound &BoundSource) References {
	if memo := p.occurrences {
		if memo.symbol == symbol { return memo.found }
	}
	mut entries := []Reference{}
	if symbol.kind == .declaration {
		p.collect_references(symbol, mut entries)
	} else {
		Reference.collect(symbol, bound, mut entries)
	}
	found := References.new(mut entries)
	p.occurrences = ReferenceMemo{symbol, found}
	return found
}

fn (p &Project) collect_references(symbol SymbolId,
	mut entries []Reference) {
	owner := p.files[symbol.owner.file] or { return }
	item := owner.index.item(symbol.owner) or { return }
	spelling := item.names[symbol.slot] or { '' }
	name := if word := Identifier.new(spelling) { word.name } else { '' }
	for _, source in p.files {
		if !source.view.text.content.contains(name) { continue }
		region := Span{0, source.view.text.content.len}
		prepared, semantics := source.lower(region) or { continue }
		bindings := p.world.bind_source(semantics) or { continue }
		bound := BoundSource{bindings, prepared}
		Reference.collect(symbol, bound, mut entries)
	}
}

fn Reference.in_file(entries []Reference,
	file FileId) []Reference {
	mut start, mut end := 0, entries.len
	for start < end {
		middle := start + (end - start) / 2
		past := entries[middle].file < file
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	first := start
	end = entries.len
	for start < end {
		middle := start + (end - start) / 2
		past := entries[middle].file <= file
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	return entries[first..end]
}

fn Reference.collect(symbol SymbolId, source &BoundSource,
	mut entries []Reference) {
	names := source.names
	file := source.source.view.id
	for slot in 0 .. names.len() {
		site := names[slot]
		if site.id.symbol != symbol { continue }
		local := symbol.owner.file == file
		declaration := local && site.selection == site.id.selection
		kind := if declaration {
			ReferenceKind.declaration
		} else {
			.reference
		}
		entries << Reference{file, site.selection, kind}
	}
}

fn Reference.compare(left &Reference, right &Reference) int {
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

fn References.new(mut entries []Reference) References {
	entries.sort_with_compare(Reference.compare)
	mut end := 0
	mut split := 0
	for entry in entries {
		if end > 0 && entry == entries[end - 1] { continue }
		entries[end] = entry
		end++
		split += int(entry.kind == .declaration)
	}
	entries.trim(end)
	found := entries
	declarations := found[..split]
	uses := found[split..]
	return References{declarations, uses}
}
