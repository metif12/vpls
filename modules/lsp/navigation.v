module lsp

import modules.text { Range }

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

pub struct LocationLink {
pub:
	origin_selection_range Range  @[json: 'originSelectionRange']
	target_uri             string @[json: 'targetUri']
	target_range           Range  @[json: 'targetRange']
	target_selection_range Range  @[json: 'targetSelectionRange']
}

pub struct DocumentHighlight {
pub:
	range text.Range
	kind  int = 1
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
	version i32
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

pub struct WorkspaceEditCapabilities {
pub:
	document_changes bool @[json: 'documentChanges']
}

pub struct RenameOptions {
pub:
	prepare_provider bool = true @[json: 'prepareProvider']
}

fn RenameOptions.negotiate(client &ClientCapabilities) ?RenameOptions {
	edit := client.workspace.workspace_edit?
	return if edit.document_changes { RenameOptions{} } else { none }
}
