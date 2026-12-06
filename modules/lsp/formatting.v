module lsp

import modules.rpc { Integer }
import modules.text { Encoding, Replacement, Snapshot }

pub struct FormattingParams {
	DocumentParams
	options FormattingOptions @[required]
}

pub struct RangeFormattingParams {
	FormattingParams
pub:
	range InputRange @[required]
}

struct FormattingOptions {
	tab_size                 string @[json: 'tabSize'; raw; required]
	insert_spaces            bool   @[json: 'insertSpaces'; required]
	trim_trailing_whitespace ?bool  @[json: 'trimTrailingWhitespace']
	insert_final_newline     ?bool  @[json: 'insertFinalNewline']
	trim_final_newlines      ?bool  @[json: 'trimFinalNewlines']
}

pub fn (p FormattingParams) validate() ! {
	Integer.unsigned(p.options.tab_size, 'tabSize')!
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
