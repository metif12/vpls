module server

import json2
import modules.lsp { ClientCapabilities, ServerCapabilities }
import modules.rpc { Fault, Message, Notification, Request, Response }
import modules.vfs
import modules.project { Workspace }

pub interface WorkspaceSource {
	load(roots []string) ![]Workspace
}

enum State {
	uninitialized
	initializing
	running
	shutdown
}

@[heap; noinit]
pub struct Session {
	workspace_source ?WorkspaceSource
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

pub fn Session.new(store &vfs.Store, source ?WorkspaceSource) &Session {
	synchronization := Documents{ store: store }
	return &Session{
		workspace_source: source
		documents:        synchronization
	}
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
		'textDocument/documentHighlight' {
			return s.document_highlights(request)
		}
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
	capabilities := s.configure(initialized.capabilities) or {
		invalid := Fault{.invalid_params, err.msg()}
		return Response.failure(request.id, invalid)
	}
	if source := s.workspace_source {
		loaded := source.load(initialized.roots()) or {
			invalid := Fault{.invalid_params, err.msg()}
			return Response.failure(request.id, invalid)
		}
		s.install_workspace(...loaded) or {
			return Response.failure(request.id, err)
		}
	}
	s.versioned_edits = capabilities.rename != none
	info := lsp.ServerInfo{'vpls', '0.1.0'}
	result := lsp.InitializeResult{capabilities, info}
	s.state = .initializing
	return Response.success(request.id, result)
}

fn (mut s Session) configure(client ClientCapabilities) !ServerCapabilities {
	document := client.text_document
	folding := document.folding_range.options()!
	tokens := client.tokens()!
	s.completion_kind = document.completion.kind()
	s.fold_options = folding
	s.symbols.document = document.document_symbol.options()
	s.symbols.workspace = client.workspace.symbol.options()
	s.definition_links = document.definition.link_support
	s.type_definition_links = document.type_definition.link_support
	s.hover_format = lsp.MarkupKind.preferred(document.hover.content_format)
	s.signature_options = document.signature_help.options()
	s.documents.encoding = client.encoding()
	s.token_options = tokens
	workspace := if s.workspace_source != none {
		lsp.WorkspaceServerCapabilities{}
	} else {
		none
	}
	return ServerCapabilities{
		...client.negotiate()
		semantic_tokens: tokens.provider
		workspace:       workspace
	}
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
