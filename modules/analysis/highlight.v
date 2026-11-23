module analysis

import modules.hir { Item, LocalKind, Span, SymbolId }
import modules.ast { DeclarationKind }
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
		.guard, .capture, .implicit { .variable }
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
		.union_type, .type_alias { .type_name }
		.enumeration { .enumeration }
		.interface_type { .interface_type }
		.field { .property }
		.enum_member { .enum_member }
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

fn (mut q HighlightQuery) highlight(token Element) Highlight {
	range := Span{token.start, token.end}
	kind := HighlightKind.lexical(token.token)
	fallback := Highlight{ range: range, kind: kind }
	lexical := fallback.kind != .none && !token.token.is_keyword()
	if token.token.is_trivia() || lexical {
		return fallback
	}
	names := q.source.names
	for q.next < names.len() {
		site := names.at(q.next)
		if site.selection.end > token.start {
			break
		}
		q.next++
	}
	if q.next == names.len() { return fallback }
	site := names.at(q.next)
	if site.selection.start > token.start || site.selection.end < token.end {
		return fallback
	}
	role, readonly := q.classify(site.id.symbol)
	mut modifiers := HighlightModifiers.zero()
	if readonly {
		modifiers.set(.readonly)
	}
	if site.id.kind == .declaration {
		modifiers.set(.declaration)
	}
	return Highlight{range, role, modifiers}
}

fn (q &HighlightQuery) classify(symbol SymbolId) (HighlightKind, bool) {
	if symbol.kind == .parameter { return .type_parameter, false }
	if symbol.kind == .local {
		local := q.source.semantics.local(symbol) or { return .none, false }
		return HighlightKind.local(local.source.local(local.id).kind), false
	}
	mut index := q.source.semantics.index
	if index.file != symbol.owner.file {
		source := q.project.source(symbol.owner.file) or { return .none, false }
		index = source.index()
	}
	item := index.item(symbol.owner) or { return .none, false }
	return HighlightKind.item(item), item.kind == .const_declaration
}
