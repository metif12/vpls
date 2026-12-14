module lsp

import modules.rpc { Fault, Integer }
import modules.formatting as fmt
import modules.text { Encoding, Replacement, Snapshot, Range }

pub struct FormattingParams {
	DocumentParams
	options FormattingOptions @[required]
}

pub fn (p FormattingParams) validate() ! {
	p.options.indentation()!
}

pub struct RangeFormattingParams {
	FormattingParams
pub:
	range InputRange @[required]
}

pub struct RangesFormattingParams {
	FormattingParams
pub:
	ranges []InputRange @[required]
}

pub struct RangeOptions {
pub:
	ranges_support bool @[json: 'rangesSupport']
}

pub struct OnTypeOptions {
pub:
	first string   = fmt.newline_trigger  @[json: 'firstTriggerCharacter']
	more  []string = fmt.closing_triggers @[json: 'moreTriggerCharacter']
}

pub struct OnTypeFormattingParams {
	PositionParams
pub:
	options FormattingOptions @[required]
	ch      string            @[required]
}

pub fn (p OnTypeFormattingParams) validate() ! {
	if p.ch.len > 4 || p.ch.len_utf8() != 1 {
		return error('expected one trigger character')
	}
}

struct FormattingOptions {
	tab_size                 string @[json: 'tabSize'; raw; required]
	insert_spaces            bool   @[json: 'insertSpaces'; required]
	trim_trailing_whitespace ?bool  @[json: 'trimTrailingWhitespace']
	insert_final_newline     ?bool  @[json: 'insertFinalNewline']
	trim_final_newlines      ?bool  @[json: 'trimFinalNewlines']
}

pub fn (o FormattingOptions) indentation() !fmt.IndentStyle {
	width := Integer.unsigned(o.tab_size, 'tabSize') or {
		return Fault{.invalid_params, err.msg()}
	}
	return fmt.IndentStyle{u32(width), o.insert_spaces}
}

pub struct TextEdit {
pub:
	range    Range
	new_text string @[json: 'newText']
}

pub fn TextEdit.replacements(original &Snapshot, changes []Replacement,
	encoding Encoding) ![]TextEdit {
	mut cursor := original.cursor(encoding)
	mut edits := []TextEdit{cap: changes.len}
	for edit in changes {
		range := cursor.range(edit.start, edit.end)!
		edits << TextEdit{range, edit.text}
	}
	return edits
}
