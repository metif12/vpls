module lsp

import modules.text { Encoding }

pub struct InitializeParams {
pub:
	capabilities ClientCapabilities @[required]
}

pub struct ClientCapabilities {
pub:
	workspace     ?WorkspaceCapabilities
	general       ?GeneralCapabilities
	text_document ?TextDocumentCapabilities @[json: 'textDocument']
}

pub struct WorkspaceCapabilities {
pub:
	symbol         ?SymbolCapabilities
	workspace_edit ?WorkspaceEditCapabilities @[json: 'workspaceEdit']
}

pub struct TextDocumentCapabilities {
pub:
	diagnostic      ?DiagnosticClientCapabilities
	completion      ?CompletionCapabilities
	definition      ?DefinitionCapabilities
	type_definition ?DefinitionCapabilities @[json: 'typeDefinition']
	hover           ?HoverCapabilities
	signature_help  ?SignatureCapabilities @[json: 'signatureHelp']
	semantic_tokens ?SemanticCapabilities  @[json: 'semanticTokens']
	document_symbol ?SymbolCapabilities    @[json: 'documentSymbol']
	folding_range   ?FoldingCapabilities   @[json: 'foldingRange']
}

pub struct DiagnosticClientCapabilities {
pub:
	dynamic_registration bool @[json: 'dynamicRegistration']
}

pub struct GeneralCapabilities {
pub:
	position_encodings ?[]string @[json: 'positionEncodings']
}

pub fn (c ClientCapabilities) encoding() Encoding {
	general := c.general or { return .utf16 }
	encodings := general.position_encodings or { return .utf16 }
	position_encodings := {
		'utf-8':  Encoding.utf8
		'utf-16': Encoding.utf16
		'utf-32': Encoding.utf32
	}
	for encoding in encodings {
		return position_encodings[encoding] or { continue }
	}
	return .utf16
}

pub struct ServerInfo {
pub:
	name    string
	version string
}

pub struct InitializeResult {
pub:
	capabilities ServerCapabilities
	server_info  ServerInfo @[json: 'serverInfo']
}

pub struct ServerCapabilities {
pub:
	position_encoding   string             @[json: 'positionEncoding']
	text_document_sync  SyncOptions        @[json: 'textDocumentSync']
	semantic_tokens     ?SemanticProvider  @[json: 'semanticTokensProvider']
	diagnostic_provider ?DiagnosticOptions @[json: 'diagnosticProvider']
	signature_help      SignatureProvider  @[json: 'signatureHelpProvider']
	rename              ?RenameOptions     @[json: 'renameProvider']
	completion          CompletionProvider @[json: 'completionProvider']

	hover               bool = true @[json: 'hoverProvider']
	definition          bool = true @[json: 'definitionProvider']
	type_definition     bool = true @[json: 'typeDefinitionProvider']
	references          bool = true @[json: 'referencesProvider']
	document_highlights bool = true @[json: 'documentHighlightProvider']
	workspace_symbols   bool = true @[json: 'workspaceSymbolProvider']
	document_symbols    bool = true @[json: 'documentSymbolProvider']
	selection_ranges    bool = true @[json: 'selectionRangeProvider']
	folding_ranges      bool = true @[json: 'foldingRangeProvider']
}

pub fn (c ClientCapabilities) negotiate() ServerCapabilities {
	name := match c.encoding() {
		.utf8 { 'utf-8' }
		.utf16 { 'utf-16' }
		.utf32 { 'utf-32' }
	}
	return ServerCapabilities{
		position_encoding:   name
		diagnostic_provider: DiagnosticOptions.negotiate(c)
		rename:              RenameOptions.negotiate(c)
	}
}

pub struct SyncOptions {
pub:
	open_close bool = true @[json: 'openClose']
	change     i32  = 2
}

pub fn (c ClientCapabilities) tokens() !TokenOptions {
	document := c.text_document or { return TokenOptions{} }
	capabilities := document.semantic_tokens or { return TokenOptions{} }
	return capabilities.options()
}
