module analysis

import modules.hir { Item, LocalKind, Span, SymbolReference }
import modules.ast { DeclarationKind }
import modules.vfs { FileId }
import modules.lexer
import modules.syntax { Element }
import modules.resolve { SourceBindings }

pub enum HighlightKind as u8 {
	none
	type_name
	structure
	enumeration
	interface_type
	type_parameter
	parameter
	variable
	property
	enum_member
	function
	method
	keyword
	comment
	string_literal
	number
}

fn HighlightKind.local(kind LocalKind) HighlightKind {
	return match kind {
		.parameter, .receiver { .parameter }
		.type_parameter { .type_parameter }
		.type_name { .type_name }
		.variable, .iterator, .receive, .reflection { .variable }
		.guard, .capture, .implicit, .contextual, .pattern { .variable }
	}
}

fn HighlightKind.item(item &Item) HighlightKind {
	if item.kind == .embedded_type { return .property }
	kind := DeclarationKind.from(item.kind) or { return .none }
	if kind == .function && item.modifiers.has(.method) { return .method }
	return match kind {
		.function { .function }
		.method { .method }
		.structure { .structure }
		.union_type, .type_alias, .sum_type { .type_name }
		.enumeration { .enumeration }
		.interface_type { .interface_type }
		.field { .property }
		.enum_member, .variant { .enum_member }
		.constant, .global { .variable }
	}
}

fn HighlightKind.lexical(kind lexer.Kind) HighlightKind {
	if kind.is_keyword() {
		return .keyword
	}
	return match kind {
		.line_comment, .block_comment, .shebang { .comment }
		.string_start, .string_text, .string_end { .string_literal }
		.raw_string, .character { .string_literal }
		.number { .number }
		else { .none }
	}
}

@[flag]
pub enum HighlightModifiers as u8 {
	declaration
	readonly
	mutable
	global
	modification
}

pub struct Highlight {
pub:
	range     Span
	kind      HighlightKind
	modifiers HighlightModifiers
}

@[noinit]
struct HighlightQuery {
	project &Project
	source  SourceBindings
mut:
	next int
}

pub fn (p &Project) highlights[T](file FileId, range Span, mut output T) ! {
	mut query := p.regions(file, range, .names)!
	for {
		node := query.next() or { return p.world.control.check() }
		if node.kind != .token {
			region := query.bind(node)!
			region.highlight(mut output)!
			continue
		}
		kind := HighlightKind.lexical(node.token)
		if kind == .none { continue }
		span := Span{node.start, node.end}
		output.write(Highlight{ range: span, kind: kind })!
	}
}

fn (region BoundRange) highlight[T](mut output T) ! {
	range := region.range
	mut query := HighlightQuery{region.project, region.source, 0}
	mut walk := region.root.walk()
	walk.skip_before(range.start)
	control := region.project.world.control
	for step := 0; ; step++ {
		if control.checkpoint(step) { return error('request cancelled') }
		token := walk.seek(.token) or { break }
		if token.start >= range.end { break }
		if token.end <= range.start { continue }
		highlight := query.highlight(token)
		if highlight.kind != .none { output.write(highlight)! }
	}
}

fn (mut q HighlightQuery) highlight(token Element) Highlight {
	range := Span{token.start, token.end}
	kind := HighlightKind.lexical(token.token)
	fallback := Highlight{ range: range, kind: kind }
	if kind !in [.none, .keyword] || token.token.is_trivia() { return fallback }
	names := q.source.names
	for q.next < names.len() {
		site := names.at(q.next)
		selection := site.selection
		if selection.end <= token.start {
			q.next++
			continue
		}
		if !selection.contains(range) { break }
		return q.classify(site.id, range)
	}
	return fallback
}

fn (q &HighlightQuery) classify(site SymbolReference, range Span) Highlight {
	mut modifiers := match site.kind {
		.declaration { HighlightModifiers.declaration }
		.modification { HighlightModifiers.modification }
		.reference { HighlightModifiers.zero() }
	}
	if site.mutable { modifiers.set(.mutable) }
	symbol := site.symbol
	unknown := Highlight{range, .none, modifiers}
	if symbol.kind == .parameter {
		return Highlight{range, .type_parameter, modifiers}
	}
	if symbol.kind == .local {
		local := q.source.semantics.local(symbol) or { return unknown }
		kind := HighlightKind.local(local.source.local(local.id).kind)
		return Highlight{range, kind, modifiers}
	}
	mut index := q.source.semantics.index
	if index.file != symbol.owner.file {
		source := q.project.source(symbol.owner.file) or { return unknown }
		index = source.index()
	}
	item := index.item(symbol.owner) or { return unknown }
	if item.kind == .const_declaration { modifiers.set(.readonly) }
	if item.kind == .global_binding { modifiers.set(.global) }
	if item.modifiers.has(.mutable) { modifiers.set(.mutable) }
	return Highlight{range, HighlightKind.item(item), modifiers}
}
