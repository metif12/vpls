module lsp

import modules.text { Range }

pub struct RenameParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
	position      InputPosition      @[required]
	new_name      string             @[json: 'newName'; required]
}

pub struct RenameOptions {
pub:
	prepare_provider bool = true @[json: 'prepareProvider']
}

fn RenameOptions.negotiate(client &ClientCapabilities) ?RenameOptions {
	edit := client.workspace?.workspace_edit?
	return if edit.document_changes { RenameOptions{} } else { none }
}

pub struct WorkspaceEditCapabilities {
pub:
	document_changes bool @[json: 'documentChanges']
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
