module lsp

import json2
import modules.text { Encoding }

pub struct InitializeParams {
pub:
	options           string = 'null'    @[json: 'initializationOptions'; raw]
	capabilities      ClientCapabilities @[required]
	root_uri          ?string            @[json: 'rootUri']
	workspace_folders ?[]WorkspaceFolder @[json: 'workspaceFolders']
}

pub fn (p InitializeParams) lenses() LensOptions {
	options := json2.decode[LensOptions](p.options) or { return LensOptions{} }
	display := options.display
	if display.implementations { return options }
	if display.references {
		kinds := display.reference_kinds or { return options }
		if kinds.len > 0 { return options }
	}
	return LensOptions{ ...options, locations: '' }
}

pub struct WorkspaceFolder {
pub:
	uri  string @[required]
	name string @[required]
}

pub fn (p InitializeParams) roots() []string {
	if folders := p.workspace_folders { return folders.map(it.uri) }
	if uri := p.root_uri { return [uri] }
	return []
}

pub struct ClientCapabilities {
pub:
	workspace     WorkspaceCapabilities
	general       ?GeneralCapabilities
	text_document TextDocumentCapabilities @[json: 'textDocument']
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

pub fn (c ClientCapabilities) tokens() !TokenOptions {
	capabilities := c.text_document.semantic_tokens or { return TokenOptions{} }
	return capabilities.options()
}

pub struct WorkspaceCapabilities {
pub:
	code_lens       RefreshCapabilities @[json: 'codeLens']
	folders         bool                @[json: 'workspaceFolders']
	diagnostics     RefreshCapabilities
	inlay_hint      RefreshCapabilities @[json: 'inlayHint']
	semantic_tokens RefreshCapabilities @[json: 'semanticTokens']
	watched_files   DynamicRegistration @[json: 'didChangeWatchedFiles']
	symbol          SymbolCapabilities
	file_operations FileOperations[bool]       @[json: 'fileOperations']
	workspace_edit  ?WorkspaceEditCapabilities @[json: 'workspaceEdit']
}

pub struct ValueSet[T] {
pub:
	value_set ?[]T @[json: 'valueSet']
}

pub struct TextDocumentCapabilities {
pub:
	synchronization SyncCapabilities
	inlay_hint      ?InlayCapabilities @[json: 'inlayHint']
	rename          RenameCapabilities
	code_action     CodeActionCapabilities @[json: 'codeAction']
	diagnostic      ?DynamicRegistration
	diagnostic_push PublishDiagnosticsCapabilities @[json: 'publishDiagnostics']
	completion      CompletionCapabilities
	definition      DefinitionCapabilities
	type_definition DefinitionCapabilities @[json: 'typeDefinition']
	implementation  DefinitionCapabilities
	hover           HoverCapabilities
	signature_help  SignatureCapabilities @[json: 'signatureHelp']
	semantic_tokens ?SemanticCapabilities @[json: 'semanticTokens']
	document_symbol SymbolCapabilities    @[json: 'documentSymbol']
	range_format    RangeOptions          @[json: 'rangeFormatting']
	folding_range   FoldingCapabilities   @[json: 'foldingRange']
}

pub struct RefreshCapabilities {
pub:
	refresh_support bool @[json: 'refreshSupport']
}

pub struct DynamicRegistration {
pub:
	dynamic_registration bool @[json: 'dynamicRegistration']
}

pub struct GeneralCapabilities {
pub:
	position_encodings ?[]string @[json: 'positionEncodings']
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

pub struct ResolveSupport {
pub:
	properties []string
}

pub struct ResolveProvider {
pub:
	resolve_provider bool @[json: 'resolveProvider']
}

pub struct ServerCapabilities {
pub:
	workspace           ?WorkspaceServerCapabilities
	position_encoding   string                 @[json: 'positionEncoding']
	text_document_sync  SyncOptions            @[json: 'textDocumentSync']
	semantic_tokens     ?SemanticProvider      @[json: 'semanticTokensProvider']
	diagnostic_provider ?DiagnosticOptions     @[json: 'diagnosticProvider']
	signature_help      SignatureProvider      @[json: 'signatureHelpProvider']
	code_lens           ?ResolveProvider       @[json: 'codeLensProvider']
	execute_command     ?ExecuteCommandOptions @[json: 'executeCommandProvider']
	code_actions        ?CodeActionOptions     @[json: 'codeActionProvider']
	rename              RenameOptions          @[json: 'renameProvider']
	completion          CompletionProvider     @[json: 'completionProvider']

	formatting       bool          @[json: 'documentFormattingProvider']
	range_formatting ?RangeOptions @[json: 'documentRangeFormattingProvider']
	on_type          OnTypeOptions @[json: 'documentOnTypeFormattingProvider']

	hover               bool = true     @[json: 'hoverProvider']
	definition          bool = true     @[json: 'definitionProvider']
	type_definition     bool = true     @[json: 'typeDefinitionProvider']
	implementation      bool = true     @[json: 'implementationProvider']
	call_hierarchy      bool = true     @[json: 'callHierarchyProvider']
	type_hierarchy      bool = true     @[json: 'typeHierarchyProvider']
	inlay_hints         ResolveProvider @[json: 'inlayHintProvider']
	document_links      ResolveProvider @[json: 'documentLinkProvider']
	references          bool = true     @[json: 'referencesProvider']
	document_highlights bool = true     @[json: 'documentHighlightProvider']
	workspace_symbols   bool = true     @[json: 'workspaceSymbolProvider']
	document_symbols    bool = true     @[json: 'documentSymbolProvider']
	selection_ranges    bool = true     @[json: 'selectionRangeProvider']
	folding_ranges      bool = true     @[json: 'foldingRangeProvider']
}

pub struct WorkspaceServerCapabilities {
pub:
	file_operations   ?FileProviders         @[json: 'fileOperations']
	workspace_folders WorkspaceFolderSupport @[json: 'workspaceFolders']
}

pub struct WorkspaceFolderSupport {
pub:
	supported            bool = true
	change_notifications bool @[json: 'changeNotifications']
}

pub struct SyncOptions {
pub:
	open_close bool = true @[json: 'openClose']
	change     i32  = 2
	save       bool
}

pub struct SyncCapabilities {
	did_save bool @[json: 'didSave']
}

pub fn (c ClientCapabilities) negotiate() ServerCapabilities {
	name := match c.encoding() {
		.utf8 { 'utf-8' }
		.utf16 { 'utf-16' }
		.utf32 { 'utf-32' }
	}
	actions := CodeActionOptions.negotiate(c)
	folders := WorkspaceFolderSupport{true, c.workspace.folders}
	workspace := WorkspaceServerCapabilities{
		workspace_folders: folders
		file_operations:   c.workspace.file_operations.provider()
	}
	sync := SyncOptions{ save: c.text_document.synchronization.did_save }
	return ServerCapabilities{
		workspace:           workspace
		text_document_sync:  sync
		position_encoding:   name
		diagnostic_provider: DiagnosticOptions.negotiate(c)
		rename:              RenameOptions{c.text_document.rename.prepare_support}
		code_actions:        actions
	}
}
