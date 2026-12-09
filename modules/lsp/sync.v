module lsp

import json2
import modules.rpc { Integer, Fault, JsonValue }
import modules.hir { Span }
import modules.vfs { FileId }
import modules.text { Edit, Encoding, Snapshot }

pub struct InputPosition {
	line      string @[raw; required]
	character string @[raw; required]
}

pub fn (p InputPosition) position() !text.Position {
	line := Integer.unsigned(p.line, 'line')!
	character := Integer.unsigned(p.character, 'character')!
	return text.Position{line, character}
}

pub fn (p InputPosition) offset(snapshot &Snapshot, encoding Encoding) !int {
	point := p.position() or { return Fault{.invalid_params, err.msg()} }
	return snapshot.offset(point, encoding) or {
		return Fault{.invalid_params, err.msg()}
	}
}

pub struct InputRange {
	start InputPosition @[required]
	end   InputPosition @[required]
}

pub fn (r InputRange) range() !text.Range {
	start := r.start.position()!
	end := r.end.position()!
	if end < start {
		return error('reversed range')
	}
	return text.Range{start, end}
}

pub fn (r InputRange) span(snapshot &Snapshot, encoding Encoding) !Span {
	fault := Fault{.invalid_params, 'invalid document range'}
	range := r.range() or { return fault }
	start := snapshot.offset(range.start, encoding) or { return fault }
	end := snapshot.offset(range.end, encoding) or { return fault }
	return Span{start, end}
}

pub struct DocumentIdentifier {
pub:
	uri string @[required]
}

pub struct FileAnchor {
pub:
	file     FileId @[required]
	revision u64    @[required]
}

pub struct DocumentVersion {
pub:
	uri     string
	version ?i32 @[json_null]
}

pub struct VersionedDocument {
	number string @[json: 'version'; raw]
pub:
	uri string @[required]
}

pub fn (d VersionedDocument) version() !i32 {
	return i32(Integer.parse(d.number)!)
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

pub struct DocumentParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
}

@[json_as_number]
pub enum SaveReason {
	manual = 1
	after_delay
	focus_out
}

pub fn (mut reason SaveReason) from_json_number(raw string) ! {
	value := Integer.parse(raw)!
	reason = SaveReason.from(int(value)) or {
		return error('invalid save reason')
	}
}

pub fn (mut reason SaveReason) from_json_string(_ string) ! {
	return error('expected an integer save reason')
}

pub struct WillSaveParams {
	DocumentParams
pub:
	reason SaveReason @[required]
}

pub struct DidSaveParams {
	DocumentParams
pub:
	text ?JsonValue @[raw]
}

pub struct DocumentRangeParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
	range         InputRange         @[required]
}

pub struct VersionedParams {
pub:
	text_document VersionedDocument @[json: 'textDocument'; required]
}

pub struct DidChangeParams {
pub:
	text_document VersionedDocument @[json: 'textDocument'; required]
	changes       []ContentChange   @[json: 'contentChanges'; required]
}

pub fn (p DidChangeParams) edits() ![]Edit {
	return p.changes.map(it.edit()!)
}

pub struct ContentChange {
	range ?string @[raw]
	text  string  @[required]
}

fn (c ContentChange) edit() !Edit {
	raw := c.range or { return Edit{ text: c.text } }
	range := json2.decode_standard[lsp.InputRange](raw, strict: true)!
	return Edit{range.range()!, c.text}
}

pub struct LogMessage {
pub:
	typ     i32 = 1 @[json: 'type']
	message string
}

pub struct WorkspaceFoldersChangeEvent {
pub:
	added   []WorkspaceFolder @[required]
	removed []WorkspaceFolder @[required]
}

pub struct DidChangeWorkspaceFoldersParams {
pub:
	event WorkspaceFoldersChangeEvent @[required]
}

@[json_as_number]
pub enum FileChangeType {
	created = 1
	changed
	deleted
}

pub struct FileEvent {
pub:
	uri  string         @[required]
	kind FileChangeType @[json: 'type'; required]
}

pub fn (mut kind FileChangeType) from_json_number(raw string) ! {
	value := Integer.parse(raw)!
	kind = FileChangeType.from(int(value)) or {
		return error('invalid file change type')
	}
}

pub fn (mut kind FileChangeType) from_json_string(_ string) ! {
	return error('expected an integer file change type')
}

pub struct FileSystemWatcher {
pub:
	glob_pattern string @[json: 'globPattern']
}

pub struct FileWatchOptions {
pub:
	watchers []FileSystemWatcher
}

pub struct Registration {
pub:
	id               string
	method           string
	register_options FileWatchOptions @[json: 'registerOptions']
}

pub struct RegistrationParams {
pub:
	registrations []Registration
}

pub struct DidChangeWatchedFilesParams {
pub:
	changes []FileEvent @[required]
}
