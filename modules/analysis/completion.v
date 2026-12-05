module analysis

import modules.ast { ImportSegment, Selector }
import modules.hir { Candidates, Span }
import modules.lexer { Identifier }
import modules.resolve {
	CompletionFilter,
	CompletionScope,
	ImportSelection,
	Namespace,
	ReferenceCursor,
}
import modules.syntax { Element }
import modules.task { Control }
import modules.vfs { View }

pub fn (s Source) module_path_at(offset int) ?ImportSegment {
	parsed := s.queries.syntax
	mut node := parsed.tree.root()
	for node.kind in [.root, .comptime_if, .comptime_block] {
		mut children := node.children()
		node = children.enclosing(offset - 1, offset)?
	}
	if node.kind != .import_declaration { return none }
	if parsed.lexical.any(it.start < offset && offset <= it.end) { return none }
	return ImportSegment.at(node, offset)
}

pub struct CompletionSite {
pub:
	view        View
	offset      int
	range       Span
	escaped     bool
	append_call bool
}

pub struct Completions {
	Candidates
	CompletionSite
	project ?&Project
}

pub fn (c Completions) declaration(candidate hir.Candidate) ?Declaration {
	return c.project?.declared(candidate.symbol?)
}

const opaque_nodes = [
	syntax.Kind.attribute_list,
	.directive,
	.comptime_member,
	.comptime_expression,
	.query_expression,
	.sql_expression,
	.asm_expression,
]!

enum Hole {
	value
	member
	field
	import_name
}

type Anchor = Hole | int | resolve.Namespace

struct CursorPath {
	token Element
	site  ?Anchor
}

fn CursorPath.at(root Element, byte int, offset int) ?CursorPath {
	if byte < root.start { return none }
	mut walk := root.walk()
	mut site := ?Anchor(none)
	mut condition := false
	for {
		node := walk.enclosing(byte, byte)?
		kind := node.kind
		named := kind in [.declaration_name, .parameter_name]
		if named || kind in opaque_nodes { return none }
		if kind == .comptime_if { condition = true }
		if kind == .comptime_block { condition = false }
		if kind == .token && condition { return none }
		if kind == .token { return CursorPath{node, site} }
		if anchor := Anchor.at(node, offset) { site = anchor }
	}
	return none
}

fn Anchor.at(node Element, at int) ?Anchor {
	if node.kind == .field_initializer {
		mut parts := node.children()
		if name := parts.token() {
			if !name.token.is_word() { return Hole.value }
			if at <= name.end { return name.start }
			return Hole.value
		}
		if value := node.children().only_node() {
			if value.kind == .name { return Hole.field }
		}
		return Hole.value
	}
	match node.kind {
		.import_symbols {
			if at <= node.start { return none }
			if at < node.trimmed_end() { return Hole.import_name }
			if node.lookup(.missing) != none { return Hole.import_name }
		}
		.block, .comptime_block { return Hole.value }
		.named_type, .qualified_type {
			mut words := node.children()
			first := words.token()?
			dot := words.token() or { return Namespace{ type_at: node.start } }
			alias := if at >= dot.end { first.borrowed_text() } else { '' }
			return Namespace{Identifier.unescape(alias), node.start}
		}
		.member_expression {
			sel := Selector.cast(node)?
			if at <= sel.dot { return none }
			if sel.site.token == .dot { return sel.dot }
			if at < sel.site.start { return Hole.member }
			if at <= sel.site.end { return sel.site.start }
		}
		.struct_expression {
			fields := node.lookup(.construction_body)?
			if at <= fields.start || at >= fields.end { return none }
			mut children := fields.children()
			part := children.enclosing(at, at)?
			if part.kind == .token { return Hole.field }
		}
		else {}
	}
	return none
}

fn (p CursorPath) has_arguments(root Element, end int) bool {
	mut token := p.token
	if end >= token.end || !token.is_significant_token() {
		mut rest := root.walk()
		rest.skip_children(token)
		token = rest.token() or { return false }
	}
	return token.token in [.left_paren, .left_bracket]
}

fn (p CursorPath) anchor(point int) ?Anchor {
	token := p.token
	if token.start + 1 == point && token.token in [.range, .ellipsis] {
		return Hole.member
	}
	if token.token == .dot && point == token.end {
		return p.site or { Anchor(Hole.member) }
	}
	interior := token.start < point && point < token.end
	blocked := match token.token {
		.whitespace { false }
		.line_comment, .block_comment, .shebang, .directive { true }
		.string_start, .string_text, .string_end { true }
		.raw_string, .character, .number { true }
		else { interior && !token.token.is_word() }
	}
	if blocked { return none }
	return p.site
}

fn CursorPath.select(root Element, offset int) ?CursorPath {
	left := CursorPath.at(root, offset - 1, offset) or {
		return CursorPath.at(root, offset, offset)
	}
	token := left.token
	if token.token.is_word() || offset == root.end { return left }
	if token.token == .line_comment || offset < token.end { return left }
	right := CursorPath.at(root, offset, offset)?
	if right.token.token.is_word() { return right }
	if token.token in [.whitespace, .dot, .colon, .left_brace] { return left }
	return right
}

pub struct CompletionQuery {
	CompletionSite
	scope CompletionScope
pub:
	prefix string
}

pub fn CompletionQuery.at(source Source, offset int,
	control Control) ?CompletionQuery {
	point := Span{offset, offset}
	root := source.region(point, control) or { return none }
	path := CursorPath.select(root, offset)?
	token := path.token
	word := token.token.is_word()
	range := if word { Span{token.start, token.end} } else { point }
	text := token.tree.source.substr_unsafe(range.start, offset)
	anchor := path.anchor(offset)?
	scope := source.completion_scope(root, range, anchor, control)?
	prefix := Identifier.unescape(text)
	escaped := word && token.tree.source[range.start] == `@`
	call := scope !is ImportSelection && !path.has_arguments(root, range.end)
	site := CompletionSite{source.view, offset, range, escaped, call}
	return CompletionQuery{site, scope, prefix}
}

fn (s Source) completion_scope(root Element, range Span, anchor Anchor,
	control Control) ?CompletionScope {
	if anchor is Namespace { return anchor }
	if anchor == Anchor(Hole.import_name) {
		at := range.start - 1
		index := s.index()
		owner := index.owner(Span{at, at})?.item
		source := index.item(owner)?.imported?
		name := Identifier.unescape(range.text(s.view.text.content))
		return ImportSelection{source, name}
	}
	if anchor is Hole && anchor != .value {
		cursor := s.recover_completion(range, anchor, control)?
		return cursor
	}
	prepared := s.prepare(root, control) or { return none }
	body := prepared.region.enclosing(range)?
	offset := if anchor is int { anchor } else { range.start }
	if cursor := ReferenceCursor.at(body, offset) { return cursor }
	if anchor is int { return none }
	if cursor := s.recover_completion(range, .value, control) { return cursor }
	return Namespace{}
}

fn (s Source) recover_completion(range Span, hole Hole,
	control Control) ?ReferenceCursor {
	index := s.index()
	id := s.query_id(range) or { return none }
	origin := index.surface.region_origin(int(id) - 1)?.range
	name := if hole == .field { 'completion: 0' } else { 'completion' }
	text := s.view.text.content
	left := text.substr_unsafe(origin.start, range.start)
	right := text.substr_unsafe(range.end, origin.end)
	input := [left, right].join(name)
	mut buffer := s.queries.parsing
	parsed := buffer.source(input, .file, control) or { return none }
	at := range.start - origin.start
	body := index.fragment_body(parsed.tree.root(), origin.start, at, control)?
	return ReferenceCursor.at(body, at)
}

pub fn (source Source) completions(offset int, limit int,
	control Control) !Completions {
	control.check()!
	source.view.text.position(offset, .utf8)!
	if limit <= 0 { return error('completion limit must be positive') }
	query := CompletionQuery.at(source, offset, control) or {
		control.check()!
		span := Span{offset, offset}
		site := CompletionSite{
			view:   source.view
			offset: offset
			range:  span
		}
		return Completions{ CompletionSite: site }
	}
	return query.complete(none, limit)
}

pub fn (q CompletionQuery) complete(project ?&Project,
	limit int) !Completions {
	if limit <= 0 { return error('completion limit must be positive') }
	filter := CompletionFilter{ prefix: q.prefix, limit: limit }
	snapshot := project or {
		local := q.scope.locals(filter)
		return Completions{local, q.CompletionSite, none}
	}
	source := snapshot.source(q.view.id) or { return error('missing source') }
	if voidptr(source.view.text) != voidptr(q.view.text) {
		return error('completion document has changed')
	}
	w := snapshot.world
	w.control.check()!
	names := w.completions(q.view.id, q.scope, filter) or { Candidates{} }
	w.control.check()!
	return Completions{names, q.CompletionSite, snapshot}
}

pub fn (s Source) import_targets(selection Span,
	control Control) []CompletionQuery {
	root := s.region(selection, control) or { return [] }
	path := CursorPath.select(root, selection.start) or { return [] }
	word := path.token
	if !word.token.is_word() || selection.end > word.end { return [] }
	mut queries := []CompletionQuery{cap: 2}
	direct := CompletionQuery.at(s, word.end, control)
	if direct != none { queries << direct }
	mut rest := root.walk()
	rest.skip_children(word)
	dot := rest.token() or { return queries }
	if dot.token != .dot { return queries }
	member := rest.token() or { return queries }
	if !member.token.is_word() { return queries }
	qualified := CompletionQuery.at(s, member.end, control)
	if qualified != none { queries << qualified }
	return queries
}
