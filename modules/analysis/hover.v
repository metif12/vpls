module analysis

import modules.hir { Item, LocalMatch, Origin, Span, SymbolId }
import modules.vfs { FileId }

@[noinit]
pub struct Declaration {
pub:
	source Source
	symbol SymbolId
	item   &Item
	origin &Origin
}

pub fn (s Source) declaration(ordinal int, slot int) ?Declaration {
	index := s.index()
	items := index.surface.items
	if ordinal <= 0 || ordinal > items.len { return none }
	at := ordinal - 1
	symbol := index.declaration(index.id(at), slot)?
	return Declaration{s, symbol, &items[at], &index.surface.origins[at]}
}

pub fn (p &Project) declared(symbol SymbolId) ?Declaration {
	if symbol.kind != .declaration { return none }
	source := p.source(symbol.owner.file)?
	source.index().slot(symbol.owner)?
	return source.declaration(symbol.owner.ordinal, symbol.slot)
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

pub fn (d Description) documentation() string {
	if d.comments == '' { return '' }
	lines := d.comments.split_into_lines()
	return lines.map(it.all_after_first('//').trim_string_left(' ')).join('\n')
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
		decl := source.declaration(symbol.owner.ordinal, symbol.slot)?
		path := p.world.import_path(file, symbol.owner.file) or { source.module_name() }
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

fn (s Source) module_name() string {
	root := s.queries.syntax.tree.root()
	mut nodes := root.children()
	header := nodes.node() or { return '' }
	if header.kind != .module_declaration { return '' }
	mut tokens := header.after(.kw_module) or { return '' }
	name := tokens.token() or { return '' }
	return name.borrowed_text()
}
