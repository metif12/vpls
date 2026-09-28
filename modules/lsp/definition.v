module lsp

import modules.text { Range }

pub struct DefinitionParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
	position      InputPosition      @[required]
}

pub struct DefinitionCapabilities {
pub:
	link_support bool @[json: 'linkSupport']
}

pub struct LocationLink {
pub:
	origin_selection_range Range  @[json: 'originSelectionRange']
	target_uri             string @[json: 'targetUri']
	target_range           Range  @[json: 'targetRange']
	target_selection_range Range  @[json: 'targetSelectionRange']
}
