module analysis

import modules.hir {
	DefinitionTarget,
	Item,
	LocalMatch,
	Origin,
	Span,
	SymbolId,
}
import modules.vfs { FileId }
import modules.lexer { Identifier }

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

pub fn (d Declaration) name() string {
	return Identifier.unescape(d.item.names[d.symbol.slot])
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
	owner := index.enclosing(point)?
	link := index.declaration_at(owner, point)?
	return Declaration.from(s, link.target)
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

@[noinit]
pub struct Resolved {
	LocalMatch
	source Source
}

pub fn (r Resolved) inferred_in(project &Project) ?string {
	bound := r.source.bind(r.link.source, project.world) or { return none }
	return bound.local_label(r.link.target)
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
	typ := bound.local_label(link.target)
	return resolved.hover(typ)
}
