module lsp

import modules.analysis { Destination }
import modules.text { Encoding, Range }
import modules.hir { OccurrenceKind }

pub struct PositionParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
	position      InputPosition      @[required]
}

pub struct DefinitionCapabilities {
pub:
	link_support bool @[json: 'linkSupport']
}

pub struct Location {
pub:
	uri   string
	range Range
}

pub fn (a Location) < (b Location) bool {
	if a.uri != b.uri { return a.uri < b.uri }
	if a.range.start != b.range.start { return a.range.start < b.range.start }
	return a.range.end < b.range.end
}

pub fn Location.from(hit Destination, encoding Encoding) !Location {
	selection := hit.source.range(hit.target.selection, encoding)!
	return Location{hit.source.view.uri, selection}
}

pub struct LocationLink {
pub:
	origin_selection_range Range  @[json: 'originSelectionRange']
	target_uri             string @[json: 'targetUri']
	target_range           Range  @[json: 'targetRange']
	target_selection_range Range  @[json: 'targetSelectionRange']
}

pub fn LocationLink.from(hit Destination, origin Range, encoding Encoding) !LocationLink {
	selected := Location.from(hit, encoding)!
	range := hit.source.range(hit.target.range, encoding)!
	return LocationLink{origin, selected.uri, range, selected.range}
}

pub struct DocumentLinkOptions {
pub:
	resolve_provider bool @[json: 'resolveProvider']
}

pub struct DocumentLink {
pub:
	range  Range
	target string
}

pub struct DocumentHighlight {
pub:
	range text.Range
	kind  int = 1
}

pub fn DocumentHighlight.from(range Range, access OccurrenceKind) DocumentHighlight {
	kind := match access {
		.declaration { 1 }
		.reference { 2 }
		.modification { 3 }
	}
	return DocumentHighlight{range, kind}
}

pub struct ReferenceContext {
pub:
	include_declaration bool @[json: 'includeDeclaration'; required]
}

pub struct ReferenceParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
	position      InputPosition      @[required]
	context       ReferenceContext   @[required]
}

pub struct RenameParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
	position      InputPosition      @[required]
	new_name      string             @[json: 'newName'; required]
}

pub struct PrepareRenameResult {
pub:
	range       Range
	placeholder string
}

pub struct TextEdit {
pub:
	range    Range
	new_text string @[json: 'newText']
}

pub struct EditDocument {
pub:
	uri     string
	version ?i32 @[json_null]
}

pub struct TextDocumentEdit {
pub:
	text_document EditDocument @[json: 'textDocument']
	edits         []TextEdit
}

pub struct WorkspaceEdit {
pub:
	document_changes []TextDocumentEdit @[json: 'documentChanges']
}

pub struct SimpleWorkspaceEdit {
pub:
	changes map[string][]TextEdit
}

pub struct WorkspaceEditCapabilities {
pub:
	document_changes bool @[json: 'documentChanges']
}

pub struct RenameCapabilities {
pub:
	prepare_support bool @[json: 'prepareSupport']
}

pub struct RenameOptions {
pub:
	prepare_provider bool @[json: 'prepareProvider']
}
