module analysis

import modules.hir { BodySource, NameSite, Span }
import modules.lexer { Identifier }
import modules.resolve { Entries, LocalRename }
import modules.syntax { Element }
import modules.vfs { FileId }

@[noinit]
pub struct RenameTarget {
	local  LocalRename
	body   BodySource
	region Element
pub:
	source Source
	range  Span
}

pub fn (mut p Project) prepare_rename(file FileId, offset int,
	parsed &File) !RenameTarget {
	source := p.source(file) or { return error('missing rename source') }
	if voidptr(source.view.text) != voidptr(parsed.text) {
		return error('rename snapshot mismatch')
	}
	bound := p.query(file, offset)!
	link := bound.definition_at(offset) or {
		return error('no resolved name at rename position')
	}
	site := bound.semantics.local(link.target.symbol) or {
		return error('only local value bindings can be renamed')
	}
	origin := source.index.origin(site.source.owner) or {
		return error('missing enclosing declaration')
	}
	region := parsed.rename_region(origin.range)!
	local := LocalRename.new(site)!
	target := RenameTarget{local, site.source, region, source, link.source}
	target.coverage(local.name)!
	return target
}

pub fn (t &RenameTarget) edits(name Identifier) !Entries[Span] {
	t.coverage(name.name)!
	t.local.check(name)!
	return t.local.ranges
}

fn (t &RenameTarget) coverage(name string) ! {
	escaped := '@${name}'
	mut walk := t.region.walk()
	for node in walk {
		t.check_node(node, name, escaped)!
	}
}

fn (t &RenameTarget) check_node(node Element, name &string, escaped &string) ! {
	opaque := match node.kind {
		.token { node.token == .string_start && node.end - node.start > 1 }
		.comptime_if, .comptime_for, .comptime_expression { true }
		.comptime_member, .comptime_block { true }
		.query_expression, .sql_expression, .asm_expression { true }
		.attribute_list, .directive, .error, .missing { true }
		else { false }
	}
	if opaque {
		return error('rename requires fully modeled syntax')
	}
	if node.kind != .token || node.token != .identifier { return }
	if !node.matches(*name) && !node.matches(*escaped) { return }
	local := NameSite.at(t.body.locals, node.start)
	reference := NameSite.at(t.body.references, node.start)
	if local == none && reference == none {
		return error('name occurs outside modeled local bindings')
	}
}

fn (f &File) rename_region(span Span) !Element {
	parsed := f.syntax
	if parsed.lexical.any(it.end >= span.start && it.start <= span.end) {
		return error('rename requires syntax without lexical errors')
	}
	if parsed.diagnostics.any(it.end >= span.start && it.start <= span.end) {
		return error('rename requires syntax without parser errors')
	}
	mut walk := parsed.tree.root().children()
	for {
		node := walk.next() or { break }
		if node.start > span.start { continue }
		if node.end < span.end { continue }
		exact := node.start == span.start && node.end == span.end
		function := exact && node.kind == .function_declaration
		if function { return node }
		walk = node.children()
	}
	return error('rename requires an ordinary function body')
}
