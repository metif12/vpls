module lsp

import modules.rpc { Integer }
import modules.text { Encoding, Snapshot }

pub struct FormattingParams {
	DocumentParams
	options FormattingOptions @[required]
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

pub fn TextEdit.formatting(original &Snapshot, output string,
	encoding Encoding) ![]TextEdit {
	edit := original.formatted_edit(output)!
	if edit.start == edit.end && edit.text == '' { return [] }
	range := original.range(edit.start, edit.end, encoding)!
	return [TextEdit{range, edit.text}]
}
