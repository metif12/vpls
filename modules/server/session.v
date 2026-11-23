module server

import modules.lexer { SourceFilter }
import modules.lsp { ClientCapabilities, ServerCapabilities }
import modules.rpc { Fault, Message, Notification, Payload, Request, Response }
import modules.task { Control }
import modules.vfs
import modules.project { SourceInputs, Workspace }

pub interface WorkspaceSource {
	canonical(uri string) !string
	files(roots []string) ![]string
	select(directories []string) ![]string
	read(uri string) !string
	filter(uri string, control Control, mut scratch []u8) !SourceFilter
	resolve(uris []string, inputs SourceInputs) ![]Workspace
}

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
	watch_files           bool
	versioned_edits       bool
	completion_kind       ?int = 6
}

pub fn Session.new(store &vfs.Store, source WorkspaceSource) &Session {
	synchronization := Documents.new(store, source)
	return &Session{
		documents: synchronization
	}
}

pub struct Silent {}

pub struct Exit {
pub:
	code int
}

pub type Action = Exit | Silent | rpc.Notification | rpc.Request | rpc.Response

pub fn (mut s Session) handle(message Message) Action {
	defer { s.documents.trim() }
	return match message {
		Request { s.execute(message) }
		Notification { s.notification(message) }
		Response { s.registered(message) }
	}
}

fn (mut s Session) execute(request Request) Response {
	cancelled := Fault{.request_cancelled, 'request cancelled'}
	s.documents.files.check() or {
		return Response.failure(request.id, cancelled)
	}
	response := if payload := s.request(request) {
		Response{request.id, payload}
	} else {
		Response.failure(request.id, err)
	}
	s.documents.files.check() or {
		return Response.failure(request.id, cancelled)
	}
	return response
}

type RequestHandler = fn (mut Session, Request) !Payload

const request_handlers = map[string]RequestHandler{
	'textDocument/diagnostic':          Session.diagnostic
	'textDocument/documentSymbol':      Session.document_symbols
	'workspace/symbol':                 Session.workspace_symbols
	'textDocument/selectionRange':      Session.selection_ranges
	'textDocument/foldingRange':        Session.folding_ranges
	'textDocument/semanticTokens/full': Session.token_report
	token_range_method:                 Session.token_report
	token_delta_method:                 Session.token_report
	'textDocument/hover':               Session.hover
	'textDocument/completion':          Session.completion
	'textDocument/signatureHelp':       Session.signature_help
	'textDocument/definition':          Session.definition
	'textDocument/typeDefinition':      Session.type_definition
	'textDocument/references':          Session.references
	'textDocument/prepareRename':       Session.prepare_rename
	'textDocument/rename':              Session.rename
	'textDocument/documentHighlight':   Session.document_highlights
}

fn (mut s Session) request(request Request) !Payload {
	if request.method == 'initialize' {
		return s.initialize(request)
	}
	if s.state == .uninitialized || s.state == .initializing {
		return Fault{.not_initialized, 'server is not initialized'}
	}
	if s.state == .shutdown {
		return Fault{.invalid_request, 'server is shut down'}
	}
	shutdown := request.method == 'shutdown'
	if shutdown && request.params != none {
		return Fault{.invalid_params, 'shutdown takes no parameters'}
	}
	if shutdown {
		s.state = .shutdown
		return Payload{}
	}
	handler := request_handlers[request.method] or {
		return Fault{.method_not_found, 'unknown method: ${request.method}'}
	}
	return handler(mut s, request)
}

fn (mut s Session) initialize(request Request) !Payload {
	if s.state != .uninitialized {
		return Fault{.invalid_request, 'initialize is only allowed once'}
	}
	initialized := request.arguments[lsp.InitializeParams]()!
	capabilities := s.configure(initialized.capabilities) or {
		return Fault{.invalid_params, err.msg()}
	}
	s.index_workspace(initialized.roots()) or {
		return Fault{.invalid_params, err.msg()}
	}
	s.versioned_edits = capabilities.rename != none
	watch := initialized.capabilities.workspace.watched_files
	s.watch_files = watch.dynamic_registration
	info := lsp.ServerInfo{'vpls', '0.1.0'}
	result := lsp.InitializeResult{capabilities, info}
	s.state = .initializing
	return Payload.from(result)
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
	return ServerCapabilities{
		...client.negotiate()
		semantic_tokens: tokens.provider
		workspace:       lsp.WorkspaceServerCapabilities{}
	}
}

fn (mut s Session) notification(note Notification) Action {
	if note.method == 'exit' {
		return Exit{if s.state == .shutdown { 0 } else { 1 }}
	}
	if note.method == 'initialized' && s.state == .initializing {
		s.state = .running
		return s.watch_workspace()
	}
	if s.state != .running {
		return Silent{}
	}
	s.synchronize(note) or {
		message := lsp.LogMessage{ message: '${note.method}: ${err.msg()}' }
		return Notification{'window/logMessage', rpc.Payload.from(message)}
	}
	return Silent{}
}
