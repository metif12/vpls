module analysis

import modules.hir { TypeClass, Occurrence, Span, LocalRename, SymbolId }
import strings
import modules.sequence { sort_unique }
import modules.task { Control }
import modules.lexer { Identifier }
import modules.syntax { Element }

@[noinit]
pub struct RenameTarget {
	local  LocalRename
	region Element
pub:
	range Span
}

pub fn (r Resolved) prepare_rename(parsed &File,
	control Control) !RenameTarget {
	if voidptr(r.source.view.text) != voidptr(parsed.text) {
		return error('rename snapshot mismatch')
	}
	if parsed.syntax.entry != .file {
		return error('rename requires complete syntax')
	}
	site := r.site
	origin := r.source.index().origin(site.source.owner) or {
		return error('missing enclosing declaration')
	}
	region := parsed.rename_region(origin.range)!
	local := LocalRename.new(site, control)!
	target := RenameTarget{local, region, r.link.source}
	target.coverage(local.name)!
	return target
}

pub fn (t &RenameTarget) edits(name Identifier) ![]Span {
	t.coverage(name.name)!
	t.local.check(name)!
	return t.local.ranges
}

fn (t &RenameTarget) coverage(name string) ! {
	escaped := '@${name}'
	for node in t.region.walk() {
		foreign := node.token == .string_start && node.end - node.start > 1
		incomplete := node.kind in [.error, .missing]
		comptime := node.kind in [.comptime_if, .comptime_for, .comptime_block]
		if foreign || incomplete || comptime || node.kind in opaque_nodes {
			return error('rename requires fully modeled syntax')
		}
		if !node.token.is_binding_name() { continue }
		if !node.matches(name) && !node.matches(escaped) { continue }
		body := t.local.body
		if local := body.local_sites.at(node.start) {
			if body.local(local.id).kind != .pattern { continue }
			return error('rename requires a verified variant binding')
		}
		site := body.reference_sites.at(node.start) or {
			return error('name occurs outside modeled local bindings')
		}
		local := body.resolve(site.id) or { continue }
		argument := body.argument_site(body.local(local)) or { continue }
		if argument.binding == .unknown {
			return error('name may denote an implicit argument')
		}
	}
}

pub fn (d Declaration) check_rename() ! {
	item := d.item
	Identifier.new(item.names[d.symbol.slot])!
	if item.modifiers.has(.conditional) || item.modifiers.has(.incomplete) {
		return error('ambiguous declaration')
	}
	match item.kind {
		.foreign_function, .foreign_struct, .foreign_union, .embedded_type {
			return error('rename requires an independent V declaration')
		}
		else {}
	}
	if item.parent < 0 { return }
	if d.source.index().surface.items[item.parent].kind == .interface_declaration {
		return error('interface contracts require coordinated renames')
	}
}

struct RenamePreview {
	original string
	updated  string
mut:
	inputs   []Source
	expected []Occurrence
}

pub fn (p &Project) rename(symbol SymbolId, name Identifier) !References {
	decl := p.declared(symbol) or { return error('stale declaration') }
	decl.check_rename()!
	spelling := decl.item.names[symbol.slot]
	if TypeClass.builtin(name.name) != none { return error('reserved type name') }
	if spelling[0].is_capital() != name.name[0].is_capital() {
		return error('rename must preserve V type and value naming')
	}
	p.world.check_contract_rename(symbol)!
	found := p.declaration_references(symbol)
	if found.dispatch.has(.shared) {
		return error('generic member has multiple targets')
	}
	control := p.world.control
	control.poll(0)!
	if found.items.len == 0 { return error('no declaration occurrences') }
	mut preview := RenamePreview{
		original: spelling
		updated:  name.text
		expected: []Occurrence{cap: found.items.len}
	}
	query := decl.regions(p)
	mut files := decl.reference_files(p.world).clone()
	for group in found.by_file() { files << group[0].file }
	sort_unique(mut files)
	for id in files {
		control.poll(0)!
		source := p.source(id) or { return error('missing rename input') }
		p.world.check_rename_scope(id, symbol, name)!
		sites := found.in_file(id).items
		query.check_coverage(source, sites)!
		preview.edit(source, sites, control)!
	}
	project := p.refresh(p.revision, preview.inputs)!
	source := project.source(symbol.owner.file) or {
		return error('missing declaration')
	}
	renamed := source.declaration(symbol.owner.ordinal, symbol.slot) or {
		return error('missing renamed declaration')
	}
	actual := project.declaration_references(renamed.symbol)
	control.poll(0)!
	preview.expected.sort()
	spelling_changed := renamed.item.names[symbol.slot] != name.text
	if spelling_changed || actual.items != preview.expected {
		return error('rename would change name resolution')
	}
	return found
}

fn (q NamedRegions) check_coverage(source Source, sites []Occurrence) ! {
	content := source.view.text.content
	mut start := 0
	for site in sites {
		hit := Identifier.find(content, q.name, start) or { return }
		if hit + q.name.len != site.range.end { break }
		start = site.range.end
	}
	Identifier.find(content, q.name, start) or { return }
	p := q.project
	symbol := q.decl.symbol
	name := q.decl.item.names[symbol.slot]
	control := p.world.control
	root := source.region(Span{0, content.len}, control)!
	mut walk := root.walk()
	mut slot := 0
	file := source.view.id
	for step := 0; ; step++ {
		control.poll(step)!
		node := walk.next() or { break }
		if node.kind in [.import_declaration, .module_declaration] {
			walk.skip_children(node)
			continue
		}
		if !node.token.is_word() || !node.matches(name) { continue }
		for slot < sites.len && sites[slot].range.end <= node.start { slot++ }
		if slot < sites.len && sites[slot].range.start == node.start { continue }
		link := p.definition(file, node.start) or {
			return error('unresolved `${name}` in ${source.view.uri}')
		}
		other := link.target.symbol
		if other == symbol { return error('incomplete declaration references') }
		target := p.declared(other) or { continue }
		if target.item.kind != .embedded_type { continue }
		base := p.type_definition(file, node.start) or { continue }
		if base.target.symbol == symbol {
			return error('rename would change an embedded field selector')
		}
	}
}

fn (mut p RenamePreview) edit(source Source, sites []Occurrence, control Control) ! {
	if sites.len == 0 { return }
	content := source.view.text.content
	delta := p.updated.len - p.original.len
	mut result := strings.new_builder(content.len + delta * sites.len)
	mut end := 0
	for slot, site in sites {
		range := site.range
		if range.start < end { return error('overlapping rename sites') }
		if range.text(content) != p.original { return error('rename spelling changed') }
		result.write_string2(content.substr_unsafe(end, range.start), p.updated)
		start := range.start + slot * delta
		renamed := Span{start, start + p.updated.len}
		p.expected << Occurrence{source.view.id, renamed, site.kind}
		end = range.end
	}
	result.write_string(content.substr_unsafe(end, content.len))
	p.inputs << source.revise(result.str(), control)!
}
