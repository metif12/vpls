module analysis

import modules.hir { Span, SymbolClass }
import modules.lexer
import modules.resolve
import modules.syntax { Element }
import modules.vfs { FileId }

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

pub fn (p &Project) highlights(file FileId, parsed &File,
	range Span) ![]Highlight {
	source := p.files[file] or { return error('missing source') }
	snapshot := source.source.view.text
	if voidptr(snapshot) != voidptr(parsed.text) {
		return error('highlight snapshot mismatch')
	}
	if range.start < 0 || range.end > parsed.text.content.len {
		return error('highlight range outside source')
	}
	if range.start > range.end {
		return error('reversed highlight range')
	}
	mut output := []Highlight{}
	if range.start == range.end {
		return output
	}
	mut walk := parsed.syntax.tree.walk()
	for node in walk {
		if node.start >= range.end { break }
		if node.kind != .token || node.end <= range.start { continue }
		highlight := p.highlight(file, source.bindings, node)
		if highlight.kind == .none { continue }
		output << highlight
	}
	return output
}

fn (p &Project) highlight(file FileId, bindings resolve.SourceBindings,
	token Element) Highlight {
	range := Span{token.start, token.end}
	kind := HighlightKind.lexical(token.token)
	fallback := Highlight{ range: range, kind: kind }
	lexical := fallback.kind != .none && !token.token.is_keyword()
	if token.token.is_trivia() || lexical {
		return fallback
	}
	link := bindings.definition_at(token.start) or { return fallback }
	if link.source.end < token.end {
		return fallback
	}
	target := p.files[link.target.symbol.owner.file] or { return fallback }
	category := target.source.semantics.classify(link.target.symbol)
	mut modifiers := HighlightModifiers.zero()
	if category == .constant {
		modifiers.set(.readonly)
	}
	local := link.target.symbol.owner.file == file
	if local && link.source == link.target.selection {
		modifiers.set(.declaration)
	}
	return Highlight{range, HighlightKind.symbol(category), modifiers}
}

fn HighlightKind.symbol(kind SymbolClass) HighlightKind {
	return match kind {
		.unknown { .none }
		.type_name { .type_name }
		.structure { .structure }
		.enumeration { .enumeration }
		.interface_type { .interface_type }
		.type_parameter { .type_parameter }
		.parameter { .parameter }
		.variable, .constant { .variable }
		.property { .property }
		.enum_member { .enum_member }
		.function { .function }
		.method { .method }
	}
}

fn HighlightKind.lexical(kind lexer.Kind) HighlightKind {
	return match kind {
		.line_comment, .block_comment, .shebang { .comment }
		.string_start, .string_text, .string_end { .string_literal }
		.raw_string, .character { .string_literal }
		.number { .number }
		else {
			if kind.is_keyword() { .keyword } else { .none }
		}
	}
}
