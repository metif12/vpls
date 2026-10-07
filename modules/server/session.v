module server

import json2
import modules.lsp
import modules.rpc { Fault, Message, Notification, Request, Response }
import modules.vfs

enum State {
	uninitialized
	initializing
	running
	shutdown
}

@[heap; noinit]
pub struct Session {
mut:
	state                 State
	documents             Documents
	symbols               SymbolOptions
	fold_options          lsp.FoldingOptions
	definition_links      bool
	type_definition_links bool
	hover_format          lsp.MarkupKind
	token_options         lsp.TokenOptions
	signature_options     lsp.SignatureOptions
	versioned_edits       bool
	completion_limit      int  = 128
	completion_kind       ?int = 6
}

pub fn Session.new(documents &vfs.Store) &Session {
	synchronization := Documents{ store: documents }
	return &Session{ documents: synchronization }
}

pub struct Silent {}

pub struct Exit {
pub:
	code int
}

pub type Action = Exit | Silent | rpc.Notification | rpc.Response

pub fn (mut s Session) handle(message Message) Action {
	return match message {
		Request { s.request(message) }
		Notification { s.notification(message) }
		Response { Silent{} }
	}
}

fn (mut s Session) request(request Request) Response {
	if request.method == 'initialize' {
		return s.initialize(request)
	}
	if s.state == .uninitialized || s.state == .initializing {
		fault := Fault{.not_initialized, 'server is not initialized'}
		return Response.failure(request.id, fault)
	}
	if s.state == .shutdown {
		fault := Fault{.invalid_request, 'server is shut down'}
		return Response.failure(request.id, fault)
	}
	if request.method == 'shutdown' {
		if request.params != none {
			fault := Fault{.invalid_params, 'shutdown takes no parameters'}
			return Response.failure(request.id, fault)
		}
		s.state = .shutdown
		return Response.success(request.id, json2.Null{})
	}
	match request.method {
		'textDocument/diagnostic' { return s.diagnostic(request) }
		'textDocument/documentSymbol' { return s.document_symbols(request) }
		'workspace/symbol' { return s.workspace_symbols(request) }
		'textDocument/selectionRange' { return s.selection_ranges(request) }
		'textDocument/foldingRange' { return s.folding_ranges(request) }
		'textDocument/semanticTokens/full',
		'textDocument/semanticTokens/range',
		'textDocument/semanticTokens/full/delta' {
			return s.semantic_tokens(request)
		}
		'textDocument/hover' { return s.hover(request) }
		'textDocument/completion' { return s.completion(request) }
		'textDocument/signatureHelp' { return s.signature_help(request) }
		'textDocument/definition' { return s.navigation(request, .definition) }
		'textDocument/typeDefinition' {
			return s.navigation(request, .type_definition)
		}
		'textDocument/references' { return s.references(request) }
		'textDocument/prepareRename' { return s.prepare_rename(request) }
		'textDocument/rename' { return s.rename(request) }
		'textDocument/documentHighlight' { return s.document_highlights(request) }
		else {}
	}
	fault := Fault{.method_not_found, 'unknown method: ${request.method}'}
	return Response.failure(request.id, fault)
}

fn (mut s Session) initialize(request Request) Response {
	if s.state != .uninitialized {
		fault := Fault{.invalid_request, 'initialize is only allowed once'}
		return Response.failure(request.id, fault)
	}
	fault := Fault{.invalid_params, 'initialize requires capabilities'}
	params := request.params or {
		return Response.failure(request.id, fault)
	}
	initialized := params.decode[lsp.InitializeParams]() or {
		return Response.failure(request.id, fault)
	}
	if document := initialized.capabilities.text_document {
		completion := document.completion or { lsp.CompletionCapabilities{} }
		s.completion_kind = completion.kind()
		folds := document.folding_range or { lsp.FoldingCapabilities{} }
		s.fold_options = folds.options() or {
			invalid := Fault{.invalid_params, err.msg()}
			return Response.failure(request.id, invalid)
		}
		options := document.document_symbol or { lsp.SymbolCapabilities{} }
		s.symbols.document = options.options()
		definition := document.definition or { lsp.DefinitionCapabilities{} }
		s.definition_links = definition.link_support
		types := document.type_definition or { lsp.DefinitionCapabilities{} }
		s.type_definition_links = types.link_support
		hover := document.hover or { lsp.HoverCapabilities{} }
		s.hover_format = lsp.MarkupKind.preferred(hover.content_format)
		signature := document.signature_help or { lsp.SignatureCapabilities{} }
		s.signature_options = signature.options()
	}
	if workspace := initialized.capabilities.workspace {
		options := workspace.symbol or { lsp.SymbolCapabilities{} }
		s.symbols.workspace = options.options()
	}
	s.documents.encoding = initialized.capabilities.encoding()
	s.token_options = initialized.capabilities.tokens() or {
		return Response.failure(request.id, fault)
	}
	capabilities := lsp.ServerCapabilities{
		...initialized.capabilities.negotiate()
		semantic_tokens: s.token_options.provider
	}
	s.versioned_edits = capabilities.rename != none
	info := lsp.ServerInfo{'vpls', '0.1.0'}
	result := lsp.InitializeResult{capabilities, info}
	s.state = .initializing
	return Response.success(request.id, result)
}

fn (mut s Session) notification(note Notification) Action {
	if note.method == 'exit' {
		return Exit{if s.state == .shutdown { 0 } else { 1 }}
	}
	if note.method == 'initialized' && s.state == .initializing {
		s.state = .running
		return Silent{}
	}
	if s.state != .running {
		return Silent{}
	}
	s.documents.synchronize(note) or {
		message := lsp.LogMessage{ message: '${note.method}: ${err.msg()}' }
		return Notification{'window/logMessage', rpc.Payload.from(message)}
	}
	return Silent{}
}
