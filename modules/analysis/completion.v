module analysis

import modules.ast {
	ImportSegment,
	FieldSlot,
	TokenCursor,
	KeyValue,
	Selector,
}
import modules.hir { Candidates, Span }
import modules.lexer { Identifier }
import modules.resolve {
	CompletionFilter,
	CompletionScope,
	RecordFields,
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

pub enum CompletionSuffix {
	plain
	call
	field
}

pub struct CompletionSite {
pub:
	view    View
	offset  int
	range   Span
	escaped bool
	suffix  CompletionSuffix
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
	import_name
}

type Anchor = FieldSlot | Hole | int | resolve.Namespace

fn Anchor.at(root Element, cursor TokenCursor, control Control) ?Anchor {
	token := cursor.token
	interior := token.start < cursor.offset && cursor.offset < token.end
	blocked := match token.token {
		.whitespace { false }
		.line_comment, .block_comment, .shebang, .directive { true }
		.string_start, .string_text, .string_end { true }
		.raw_string, .character, .number { true }
		else { interior && !token.token.is_word() }
	}
	dots := token.token in [.range, .ellipsis]
	half_dot := dots && cursor.offset == token.start + 1
	if blocked && !half_dot { return none }
	mut walk := root.walk()
	mut site := ?Anchor(none)
	mut condition := false
	closed := token.token == .right_brace && cursor.offset == token.end
	for {
		node := walk.enclosing(token.start, token.end)?
		kind := node.kind
		if kind in [.declaration_name, .parameter_name] { return none }
		if kind in opaque_nodes { return none }
		if kind == .comptime_if { condition = true }
		if kind == .comptime_block { condition = false }
		if kind == .token { break }
		if condition || half_dot { continue }
		if closed && kind == .struct_expression {
			if node.trimmed_end() == cursor.offset { return none }
		}
		if fields := cursor.fields(node, control) { return fields }
		if anchor := Anchor.from(node, cursor.offset) { site = anchor }
	}
	if condition { return none }
	if half_dot { return Hole.member }
	if token.token == .dot && token.end == cursor.offset {
		return site or { Anchor(Hole.member) }
	}
	return site
}

fn Anchor.from(node Element, at int) ?Anchor {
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
		.field_initializer {
			field := KeyValue.read(node, node.kind) or { return Hole.value }
			if at <= field.key.end { return field.key.start }
			return Hole.value
		}
		else {}
	}
	return none
}

fn CompletionSuffix.after(root Element, cursor TokenCursor,
	scope CompletionScope) CompletionSuffix {
	if scope is ImportSelection { return .plain }
	mut next := cursor.token.token
	at_end := cursor.offset == cursor.token.end
	if next.is_word() || next.is_trivia() || at_end {
		mut rest := root.walk()
		rest.skip_children(cursor.token)
		next = if token := rest.token() { token.token } else { .eof }
	}
	if scope is RecordFields {
		return if next == .colon { .plain } else { .field }
	}
	return if next in [.left_paren, .left_bracket] { .plain } else { .call }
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
	cursor := TokenCursor.at(root, offset)?
	token := cursor.token
	word := token.token.is_word()
	range := if word { Span{token.start, token.end} } else { point }
	anchor := Anchor.at(root, cursor, control)?
	scope := source.completion_scope(root, range, anchor, control)?
	escaped := word && token.tree.source[range.start] == `@`
	suffix := CompletionSuffix.after(root, cursor, scope)
	site := CompletionSite{source.view, offset, range, escaped, suffix}
	return CompletionQuery{site, scope, cursor.prefix()}
}

fn (s Source) completion_scope(root Element, range Span, anchor Anchor,
	control Control) ?CompletionScope {
	if anchor is Namespace { return anchor }
	if anchor is Hole && anchor == .import_name {
		at := range.start - 1
		index := s.index()
		owner := index.owner(Span{at, at})?.item
		source := index.item(owner)?.imported?
		name := Identifier.unescape(range.text(s.view.text.content))
		return ImportSelection{source, name}
	}
	if anchor is Hole && anchor == .member {
		cursor := s.recover_completion(range, control)?
		return cursor
	}
	prepared := s.prepare(root, control) or { return none }
	body := prepared.region.enclosing(range)?
	if anchor is FieldSlot {
		owner := ReferenceCursor.at(body, anchor.owner)?
		return RecordFields{owner, anchor}
	}
	if anchor is int { return ReferenceCursor.at(body, anchor) }
	if site := ReferenceCursor.at(body, range.start) { return site }
	if site := s.recover_completion(range, control) { return site }
	return Namespace{}
}

fn (s Source) recover_completion(range Span,
	control Control) ?ReferenceCursor {
	index := s.index()
	id := s.query_id(range) or { return none }
	origin := index.surface.region_origin(int(id) - 1)?.range
	text := s.view.text.content
	left := text.substr_unsafe(origin.start, range.start)
	right := text.substr_unsafe(range.end, origin.end)
	input := [left, right].join('completion')
	mut buffer := s.queries.parsing
	parsed := buffer.source(input, .file, control) or { return none }
	at := range.start - origin.start
	body := index.fragment_body(parsed.tree.root(), origin.start, at, control)?
	return ReferenceCursor.at(body, at)
}

pub fn (source Source) completions(offset int, limit int,
	control Control) !Completions {
	control.poll(0)!
	source.view.text.position(offset, .utf8)!
	if limit <= 0 { return error('completion limit must be positive') }
	query := CompletionQuery.at(source, offset, control) or {
		control.poll(0)!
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
	w.control.poll(0)!
	names := w.completions(q.view.id, q.scope, filter) or { Candidates{} }
	w.control.poll(0)!
	return Completions{names, q.CompletionSite, snapshot}
}

pub fn (s Source) import_targets(selection Span,
	control Control) []CompletionQuery {
	root := s.region(selection, control) or { return [] }
	path := TokenCursor.at(root, selection.start) or { return [] }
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
