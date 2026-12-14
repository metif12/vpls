module analysis

import modules.ast { FieldSlot, TokenCursor, KeyValue, Selector }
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

struct CompletionInput {
	Source
	root    Element
	control Control
}

fn (s CompletionInput) anchor(cursor TokenCursor) ?Anchor {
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
	mut walk := s.root.walk()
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
		literal := closed && kind == .struct_expression
		if literal && node.trimmed_end() == cursor.offset { return none }
		if fields := cursor.fields(node, s.control) { return fields }
		if anchor := Anchor.from(node, cursor.offset) { site = anchor }
	}
	if condition { return none }
	if half_dot { return Hole.member }
	if token.token == .dot && token.end == cursor.offset {
		return site or { Anchor(Hole.member) }
	}
	return site
}

fn (s CompletionInput) suffix(cursor TokenCursor,
	scope CompletionScope) CompletionSuffix {
	if scope is ImportSelection { return .plain }
	mut next := cursor.token.token
	at_end := cursor.offset == cursor.token.end
	if next.is_word() || next.is_trivia() || at_end {
		mut rest := s.root.walk()
		rest.skip_children(cursor.token)
		next = if token := rest.token() { token.token } else { .eof }
	}
	if scope is RecordFields {
		return if next == .colon { .plain } else { .field }
	}
	return if next in [.left_paren, .left_bracket] { .plain } else { .call }
}

fn (s CompletionInput) at(offset int) ?CompletionQuery {
	cursor := TokenCursor.at(s.root, offset)?
	token := cursor.token
	word := token.token.is_word()
	mut range := Span{offset, offset}
	if word { range = Span{token.start, token.end} }
	anchor := s.anchor(cursor)?
	scope := s.scope(range, anchor)?
	escaped := word && token.tree.source[range.start] == `@`
	suffix := s.suffix(cursor, scope)
	site := CompletionSite{s.view, offset, range, escaped, suffix}
	return CompletionQuery{site, scope, cursor.prefix()}
}

fn (s CompletionInput) scope(range Span, anchor Anchor) ?CompletionScope {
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
		return CompletionScope(s.recover(range)?)
	}
	prepared := s.prepare(s.root, s.control) or { return none }
	body := prepared.region.enclosing(range)?
	if anchor is FieldSlot {
		owner := ReferenceCursor.at(body, anchor.owner)?
		return RecordFields{owner, anchor}
	}
	if anchor is int { return ReferenceCursor.at(body, anchor) }
	if site := ReferenceCursor.at(body, range.start) { return site }
	if site := s.recover(range) { return site }
	return Namespace{}
}

fn (s CompletionInput) recover(range Span) ?ReferenceCursor {
	index := s.index()
	id := s.query_id(range) or { return none }
	origin := index.surface.region_origin(int(id) - 1)?.range
	text := s.view.text.content
	left := text.substr_unsafe(origin.start, range.start)
	right := text.substr_unsafe(range.end, origin.end)
	input := [left, right].join('completion')
	mut buffer := s.queries.parsing
	parsed := buffer.source(input, .file, s.control) or { return none }
	at := range.start - origin.start
	root := parsed.tree.root()
	body := index.fragment_body(root, origin.start, at, s.control)?
	return ReferenceCursor.at(body, at)
}

type Anchor = FieldSlot | Hole | int | resolve.Namespace

fn Anchor.from(node Element, at int) ?Anchor {
	kind := node.kind
	if kind in [.block, .comptime_block] { return Hole.value }
	if kind == .import_symbols {
		if at <= node.start { return none }
		if at < node.trimmed_end() { return Hole.import_name }
		if node.lookup(.missing) != none { return Hole.import_name }
		return none
	}
	if kind in [.named_type, .qualified_type] {
		mut words := node.children()
		first := words.token()?
		plain := Namespace{ type_at: node.start }
		dot := words.token() or { return plain }
		if at < dot.end { return plain }
		name := Identifier.unescape(first.borrowed_text())
		return Namespace{name, node.start}
	}
	if kind == .field_initializer {
		field := KeyValue.read(node, kind) or { return Hole.value }
		if at <= field.key.end { return field.key.start }
		return Hole.value
	}
	if kind != .member_expression { return none }
	selector := Selector.cast(node)?
	if at <= selector.dot { return none }
	if selector.site.token == .dot { return selector.dot }
	if at < selector.site.start { return Hole.member }
	if at <= selector.site.end { return selector.site.start }
	return none
}

pub struct CompletionQuery {
	CompletionSite
	scope CompletionScope
pub:
	prefix string
}

pub fn (q CompletionQuery) complete(base ?&Project,
	limit int) !Completions {
	if limit <= 0 { return error('completion limit must be positive') }
	filter := CompletionFilter{ prefix: q.prefix, limit: limit }
	snapshot := base or {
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

pub fn (q CompletionQuery) imports(snapshot &Project,
	mode NameMatch) ?ImportQuery {
	search := q.scope.imports(snapshot.world, q.view.id)?
	if !search.accepts_query(q.prefix, mode == .exact) { return none }
	source := snapshot.source(q.view.id)?
	section := ImportSection.read(source)?
	fold := q.prefix == q.prefix.to_lower_ascii()
	pattern := ExportPattern{q.prefix, mode, fold}
	return ImportQuery{q.CompletionSite, search, section, pattern}
}
