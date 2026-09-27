module lsp

import json2
import modules.rpc { Integer }
import modules.text { Edit }

pub struct InputPosition {
	line      string @[raw; required]
	character string @[raw; required]
}

pub fn (p InputPosition) position() !text.Position {
	line := Integer.parse(p.line)!
	character := Integer.parse(p.character)!
	if line < 0 || character < 0 {
		return error('expected a nonnegative position')
	}
	return text.Position{int(line), int(character)}
}

struct InputRange {
	start InputPosition @[required]
	end   InputPosition @[required]
}

pub struct DocumentIdentifier {
pub:
	uri string @[required]
}

pub struct VersionedDocument {
	number ?string @[json: 'version'; raw]
pub:
	uri string @[required]
}

pub fn (d VersionedDocument) version() !i32 {
	source := d.number or { return error('missing document version') }
	return i32(Integer.parse(source)!)
}

pub struct DocumentItem {
	VersionedDocument
pub:
	language_id string @[json: 'languageId'; required]
	text        string @[required]
}

pub struct DidOpenParams {
pub:
	text_document DocumentItem @[json: 'textDocument'; required]
}

pub struct DidCloseParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
}

pub struct DidChangeParams {
	changes ?string @[json: 'contentChanges'; raw]
pub:
	text_document VersionedDocument @[json: 'textDocument'; required]
}

pub struct ContentChange {
	range ?string @[raw]
	text  string  @[required]
}

pub fn (p DidChangeParams) edits() ![]Edit {
	raw := p.changes or { return error('missing contentChanges') }
	changes := json2.decode[[]lsp.ContentChange](raw, strict: true)!
	mut edits := []Edit{cap: changes.len}
	for change in changes {
		edits << change.edit()!
	}
	return edits
}

fn (c ContentChange) edit() !Edit {
	raw := c.range or { return Edit{ text: c.text } }
	range := json2.decode[lsp.InputRange](raw, strict: true)!
	start := range.start.position()!
	end := range.end.position()!
	return Edit{text.Range{start, end}, c.text}
}

pub struct LogMessage {
pub:
	typ     i32 = 1 @[json: 'type']
	message string
}
