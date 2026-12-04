module analysis

import modules.hir {
	DefinitionTarget,
	Item,
	ItemId,
	LocalMatch,
	Origin,
	Span,
	SymbolId,
}
import modules.vfs { FileId }

pub struct Destination {
	DefinitionTarget
pub:
	source Source
}

@[noinit]
pub struct Declaration {
	Destination
pub:
	item   &Item
	origin &Origin
}

fn Declaration.from(source Source, target DefinitionTarget) Declaration {
	surface := source.index().surface
	slot := target.symbol.owner.ordinal - 1
	hit := Destination{target, source}
	return Declaration{hit, &surface.items[slot], &surface.origins[slot]}
}

pub fn (s Source) declaration(ordinal int, slot int) ?Declaration {
	index := s.index()
	if ordinal <= 0 || ordinal > index.surface.items.len { return none }
	owner := index.id(ordinal - 1)
	target := index.definition(index.declaration(owner, slot)?)?
	return Declaration.from(s, target)
}

pub fn (s Source) declaration_at(offset int) ?Declaration {
	point := Span{offset, offset}
	index := s.index()
	owner := index.owner(point)?
	link := index.declaration_at(owner.item, point)?
	return Declaration.from(s, link.target)
}

pub fn (p &Project) declaration(owner ItemId) ?Declaration {
	source := p.source(owner.file)?
	target := source.index().declaration_target(owner)?
	return Declaration.from(source, target)
}

pub fn (p &Project) declared(symbol SymbolId) ?Declaration {
	if symbol.kind != .declaration { return none }
	source := p.source(symbol.owner.file)?
	return Declaration.from(source, source.index().definition(symbol)?)
}

pub enum SignatureExtent {
	header
	members
}

pub fn (d Declaration) describe(extent SignatureExtent) Description {
	content := d.source.view.text.content
	header := d.origin.signature
	end := if extent == .members { header.with_members } else { header.end }
	signature := content.substr_unsafe(header.start, end)
	return Description{signature, d.origin.documentation.text(content)}
}

pub struct Description {
pub:
	signature string
	comments  string
}

pub fn (d Description) doc_lines() []string {
	mut lines := d.comments.split_into_lines()
	for mut line in lines {
		marker := line.index_('//')
		start := if marker >= 0 { marker + 2 } else { 0 }
		space := start < line.len && line[start] == ` `
		line = line.substr_unsafe(start + int(space), line.len)
	}
	return lines
}

@[noinit]
pub struct Hover {
	Description
pub:
	range       Span
	module_path string
}

pub fn (h Hover) display() string {
	if h.module_path == '' { return h.signature }
	return 'module ${h.module_path}\n\n${h.signature}'
}

@[noinit]
pub struct Resolved {
	LocalMatch
	source Source
}

pub fn (r Resolved) inferred_in(p &Project) ?string {
	bound := r.source.bind(r.link.source, p.world) or { return none }
	return bound.local_label(r.site)
}

pub fn (r Resolved) hover(inferred ?string) Hover {
	header := r.signature(r.source.view.text.content)
	label := if typ := inferred { '${header} ${typ}' } else { header }
	return Hover{Description{ signature: label }, r.link.source, ''}
}

pub fn (p &Project) hover(file FileId, offset int) ?Hover {
	link := p.definition(file, offset)?
	symbol := link.target.symbol
	source := p.source(symbol.owner.file)?
	if symbol.kind == .declaration {
		decl := Declaration.from(source, link.target)
		module_name := source.index().surface.module_name
		path := p.world.import_path(file, symbol.owner.file) or { module_name }
		return Hover{decl.describe(.members), link.source, path}
	}
	if symbol.kind == .parameter {
		name := link.target.selection.text(source.view.text.content)
		description := Description{ signature: 'type parameter ${name}' }
		return Hover{description, link.source, ''}
	}
	point := Span{offset, offset}
	bound := source.bind(point, p.world) or { return none }
	local := bound.semantics.local(symbol)?
	resolved := Resolved{LocalMatch{local, link}, source}
	typ := bound.local_label(local)
	return resolved.hover(typ)
}
