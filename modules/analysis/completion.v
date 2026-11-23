module analysis

import modules.task { Control }
import modules.hir { Body, Region, Span, Candidates }
import modules.syntax { Element }

pub struct Completions {
	Candidates
pub:
	range Span
}

pub struct MemberSelector {
	source   Source
	receiver int
	prefix   string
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
		if node.kind != .member_expression { continue }
		mut parts := walk
		receiver := parts.node() or { continue }
		separator := parts.token() or { continue }
		if separator.start != dot || receiver.kind != .name { continue }
		mut tokens := receiver.children()
		name := tokens.token() or { return none }
		site := CompletionSite.at(root, offset) or { return none }
		return MemberSelector{source, name.start, site.prefix, site.range}
	}
	return none
}

pub fn (s MemberSelector) complete(project &Project, limit int) !Completions {
	point := Span{s.receiver, s.receiver}
	bound := s.source.bind(point, project.world)!
	members := bound.members(s.receiver, s.prefix, limit)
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
	for body in source.bodies {
		if s.range.start < body.range.start || s.range.end > body.range.end {
			continue
		}
		item := source.index.item(body.owner) or { continue }
		if item.kind != .function_declaration {
			continue
		}
		return body
	}
	return none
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
