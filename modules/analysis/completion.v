module analysis

import modules.ast { Selector }
import modules.task { Control }
import modules.hir { Body, Region, Span, Candidates }
import modules.syntax { Element }
import modules.vfs { View }

pub struct Completions {
	Candidates
pub:
	range Span
}

pub struct MemberSelector {
	view   View
	member int
	prefix string
pub:
	range Span
}

pub fn MemberSelector.at(source Source, offset int, control Control) ?MemberSelector {
	text := source.view.text.content
	if offset <= 0 || offset > text.len { return none }
	mut start := offset
	for start > 0 {
		byte := text[start - 1]
		if !byte.is_alnum() && byte !in [`_`, `@`] { break }
		start--
	}
	if start == 0 || text[start - 1] != `.` { return none }
	dot := start - 1
	root := source.region(Span{dot, dot}, control) or { return none }
	mut walk := root.children()
	for {
		node := walk.enclosing(dot, dot) or { return none }
		if opaque_syntax(node.kind) { return none }
		walk = node.children()
		selector := Selector.cast(node) or { continue }
		if selector.dot != dot { continue }
		site := CompletionSite.at(root, offset) or { return none }
		member := selector.site.start
		return MemberSelector{source.view, member, site.prefix, site.range}
	}
	return none
}

pub fn (s MemberSelector) complete(project &Project, limit int) !Completions {
	source := project.source(s.view.id) or { return error('missing source') }
	if voidptr(source.view.text) != voidptr(s.view.text) {
		return error('completion document has changed')
	}
	w := project.world
	point := Span{s.member, s.member}
	region, _ := source.prepare(point, w.control)!
	mut members := Candidates{}
	if lookup := w.member_at(region, s.member) {
		members = lookup.candidates(s.prefix, limit) or { Candidates{} }
	}
	w.control.check()!
	return Completions{members, s.range}
}

struct CompletionSite {
	range  Span
	prefix string
}

fn (s CompletionSite) collect(body &Body, limit int) ?Candidates {
	reference := body.reference_sites.at(s.range.start)?
	return body.completions(reference.id, s.prefix, limit)
}

fn (s CompletionSite) enclosing(source &Region) ?&Body {
	body := source.enclosing(s.range)?
	item := source.index.item(body.owner)?
	return if item.kind == .function_declaration { body } else { none }
}

fn CompletionSite.at(root Element, offset int) ?CompletionSite {
	mut token := CompletionSite.token(root, offset - 1) or {
		CompletionSite.token(root, offset)?
	}
	at_end := offset == root.end
	if token.token != .identifier && !at_end {
		token = CompletionSite.token(root, offset)?
	}
	if token.token == .identifier {
		range := Span{token.start, token.end}
		text := root.tree.source
		escaped := offset > token.start && text[token.start] == `@`
		prefix := text[token.start + int(escaped)..offset]
		return CompletionSite{range, prefix}
	}
	blocked := match token.token {
		.whitespace { false }
		.line_comment, .block_comment, .shebang, .directive { true }
		.string_start, .string_text, .string_end { true }
		.raw_string, .character, .number { true }
		else { token.start < offset && offset < token.end }
	}
	if blocked {
		return none
	}
	return CompletionSite{ range: Span{offset, offset} }
}

fn CompletionSite.token(root Element, offset int) ?Element {
	if offset < root.start {
		return none
	}
	mut walk := root.children()
	for {
		node := walk.enclosing(offset, offset) or { return none }
		declared := node.kind in [.declaration_name, .parameter_name]
		if declared || opaque_syntax(node.kind) {
			return none
		}
		if node.kind == .token {
			return node
		}
	}
	return none
}

fn opaque_syntax(kind syntax.Kind) bool {
	return match kind {
		.attribute_list, .directive, .comptime_member, .comptime_block { true }
		.comptime_if, .comptime_for, .comptime_expression { true }
		.query_expression, .sql_expression, .asm_expression { true }
		else { false }
	}
}
