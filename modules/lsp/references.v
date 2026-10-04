module lsp

import modules.text

pub struct DocumentHighlight {
pub:
	range text.Range
	kind  int = 1
}

pub struct ReferenceParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
	position      InputPosition      @[required]
	context       ReferenceContext   @[required]
}

pub struct ReferenceContext {
pub:
	include_declaration bool @[json: 'includeDeclaration'; required]
}
