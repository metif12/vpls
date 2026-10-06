module lsp

pub struct TokenParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
}

pub struct TokenRangeParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
	range         InputRange         @[required]
}

pub struct TokenDeltaParams {
pub:
	text_document      DocumentIdentifier @[json: 'textDocument'; required]
	previous_result_id string             @[json: 'previousResultId'; required]
}

pub struct SemanticTokens {
pub:
	result_id ?string @[json: 'resultId']
	data      []u32
}

pub struct TokenEdit {
pub:
	start        int
	delete_count int @[json: 'deleteCount']
	data         []u32
}

pub struct TokenDelta {
pub:
	result_id string @[json: 'resultId']
	edits     []TokenEdit
}
