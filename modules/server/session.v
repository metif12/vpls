module server

import modules.formatting { DocumentFormatter }
import modules.lsp {
	FoldingRange,
	SymbolDocument,
	DocumentParams,
	DocumentRangeParams,
	NavigationCapabilities,
	ServerCapabilities,
	TokenDeltaParams,
}
import modules.rpc {
	Fault,
	Message,
	Notification,
	Payload,
	RemoteError,
	Request,
	Response,
}
import modules.task { Control }
import modules.vfs
import modules.project {
	WorkspaceInputs,
	RenamePlan,
	PathRenames,
	ImportInputs,
	ImportLookup,
	RunFile,
	Workspace,
}

pub interface WorkspaceSource {
	project.PathResolver

	read(uri string) !string
	run_file(uri string) !RunFile
	imports(uri string, inputs ImportInputs) !ImportLookup
	discover(input WorkspaceInputs) !Workspace
	rename_files(moves PathRenames, input WorkspaceInputs) !RenamePlan
}

enum State {
	uninitialized
	initializing
	running
	shutdown
}

const token_refresh = 'workspace/semanticTokens/refresh'
const lens_refresh = 'workspace/codeLens/refresh'
const hint_refresh = 'workspace/inlayHint/refresh'
const diagnostic_refresh = 'workspace/diagnostic/refresh'

@[flag]
enum RefreshScope {
	document
	workspace
}

enum RefreshState {
	idle
	queued
	pending
	dirty
}

struct Subscription {
mut:
	scope RefreshScope
	state RefreshState
}

type RefreshQueue = map[string]Subscription

fn (mut q RefreshQueue) observe(method string, scope RefreshScope) {
	sub := q[method] or { return }
	q[method].scope = sub.scope | scope
}

fn (mut q RefreshQueue) changed(scope RefreshScope) Action {
	for _, mut sub in q {
		if !sub.scope.has(scope) { continue }
		if sub.state == .idle { sub.state = .queued }
		if sub.state == .pending { sub.state = .dirty }
	}
	return q.dispatch()
}

fn (mut q RefreshQueue) acknowledge(method string, response Response) Action {
	sub := q[method] or { return Silent{} }
	if sub.state !in [.pending, .dirty] { return Silent{} }
	retry := sub.state == .dirty && response.outcome !is RemoteError
	q[method].state = if retry { .queued } else { .idle }
	return q.dispatch()
}

fn (mut q RefreshQueue) dispatch() Action {
	for method, mut sub in q {
		if sub.state != .queued { continue }
		sub.state = .pending
		return Request{ id: method, method: method }
	}
	return Silent{}
}

@[heap; noinit]
pub struct Session {
	formatter ?DocumentFormatter
mut:
	state              State
	documents          Documents
	outline_options    lsp.SymbolOptions
	fold_options       lsp.FoldingOptions
	navigation         NavigationCapabilities
	hover_format       lsp.MarkupKind
	token_options      lsp.TokenOptions
	refresh            RefreshQueue
	signature_options  lsp.SignatureOptions
	inlay_fields       lsp.HintFields
	format_on_save     bool
	watch_files        bool
	versioned_edits    bool
	action_options     lsp.CodeActionOptions
	lenses             lsp.LensOptions
	completion_options lsp.CompletionOptions
}

pub fn Session.new(store &vfs.Store, source WorkspaceSource,
	formatter ?DocumentFormatter) &Session {
	synchronization := Documents.new(store, source)
	return &Session{
		formatter: formatter
		documents: synchronization
	}
}

pub struct Silent {}

pub struct Exit {
pub:
	code int
}

pub type Action = DocumentJob | Exit | Silent | rpc.Notification | rpc.Request | rpc.Response

@[params]
pub struct RequestContext {
	Control
	output     ?&Outbox
	background ?Registration
}

struct Call {
	Request
	RequestContext
}

const request_cancelled = Fault{.request_cancelled, 'request cancelled'}

fn (call Call) execute(mut session Session) Action {
	call.poll(0) or { return Response.failure(call.id, request_cancelled) }
	action := session.request(call) or {
		Action(Response.failure(call.id, err))
	}
	call.poll(0) or { return Response.failure(call.id, request_cancelled) }
	return action
}

pub fn (mut s Session) handle(message Message, context RequestContext) Action {
	s.documents.files.cancel_with(context.token)
	defer {
		s.documents.files.cancel_with(none)
		s.documents.trim()
	}
	return match message {
		Request {
			call := Call{message, context}
			call.execute(mut s)
		}
		Notification { s.notification(message) }
		Response { s.acknowledged(message) }
	}
}

type RequestHandler = fn (mut Session, Call) !Payload

const request_handlers = map[string]RequestHandler{
	'textDocument/diagnostic':           Session.diagnostic
	'workspace/diagnostic':              Session.workspace_diagnostics
	'textDocument/documentSymbol':       Session.structure[SymbolDocument]
	'workspace/willRenameFiles':         Session.will_rename_files
	'workspace/symbol':                  Session.workspace_symbols
	'workspaceSymbol/resolve':           Session.resolve_symbol
	'textDocument/selectionRange':       Session.selection_ranges
	'textDocument/foldingRange':         Session.structure[FoldingRange]
	'textDocument/semanticTokens/full':  Session.tokens[DocumentParams]
	token_range_method:                  Session.tokens[DocumentRangeParams]
	token_delta_method:                  Session.tokens[TokenDeltaParams]
	'textDocument/hover':                Session.hover
	'completionItem/resolve':            Session.resolve_completion
	'textDocument/completion':           Session.completion
	'textDocument/signatureHelp':        Session.signature_help
	'textDocument/documentColor':        Session.document_colors
	'textDocument/colorPresentation':    Session.color_presentation
	'textDocument/documentLink':         Session.document_links
	'documentLink/resolve':              Session.resolve_link
	'textDocument/inlayHint':            Session.inlay_hints
	'inlayHint/resolve':                 Session.resolve_inlay
	goto_declaration:                    Session.navigate
	'textDocument/definition':           Session.navigate
	goto_type:                           Session.navigate
	goto_impl:                           Session.navigate
	prepare_calls_method:                Session.prepare_hierarchy
	'textDocument/prepareTypeHierarchy': Session.prepare_hierarchy
	incoming_calls_method:               Session.related_calls
	'callHierarchy/outgoingCalls':       Session.related_calls
	supertypes_method:                   Session.related_types
	'typeHierarchy/subtypes':            Session.related_types
	'textDocument/references':           Session.references
	'codeLens/resolve':                  Session.resolve_lens
	'textDocument/codeLens':             Session.code_lenses
	'workspace/executeCommand':          Session.execute_command
	'textDocument/codeAction':           Session.code_actions
	'codeAction/resolve':                Session.resolve_action
	'textDocument/prepareRename':        Session.prepare_rename
	'textDocument/rename':               Session.rename
	'textDocument/documentHighlight':    Session.document_highlights
	'textDocument/onTypeFormatting':     Session.on_type_formatting
}

fn (mut s Session) request(request Call) !Action {
	if request.method == 'initialize' {
		return Response{request.id, s.initialize(request.Request)!}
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
		return Response{request.id, Payload{}}
	}
	if format := external_formats[request.method] {
		return format(mut s, request)
	}
	handler := request_handlers[request.method] or {
		return Fault{.method_not_found, 'unknown method: ${request.method}'}
	}
	return Response{request.id, handler(mut s, request)!}
}

fn (mut s Session) initialize(request Request) !Payload {
	if s.state != .uninitialized {
		return Fault{.invalid_request, 'initialize is only allowed once'}
	}
	initialized := request.arguments[lsp.InitializeParams]()!
	capabilities := s.configure(initialized) or {
		return Fault{.invalid_params, err.msg()}
	}
	s.action_options = capabilities.code_actions or { lsp.CodeActionOptions{} }
	watch := initialized.capabilities.workspace.watched_files
	s.watch_files = watch.dynamic_registration
	info := lsp.ServerInfo{'vpls', '0.1.0'}
	result := lsp.InitializeResult{capabilities, info}
	s.state = .initializing
	return Payload.from(result)
}

fn (mut s Session) configure(params lsp.InitializeParams) !ServerCapabilities {
	client := params.capabilities
	document := client.text_document
	edits := client.workspace.workspace_edit or { lsp.WorkspaceEditCapabilities{} }
	s.versioned_edits = edits.document_changes
	folding := document.folding_range.options()!
	tokens := client.tokens()!
	folders := project.WorkspaceRoots{}.update(params.roots(), [])!
	s.documents.folders = folders.after
	s.completion_options = document.completion.options()
	s.fold_options = folding
	s.outline_options = document.document_symbol.options()
	s.documents.symbols.options = client.workspace.symbol.options()
	s.navigation = document.NavigationCapabilities
	s.hover_format = lsp.MarkupKind.preferred(document.hover.content_format)
	s.signature_options = document.signature_help.options()
	s.inlay_fields = lsp.HintFields.negotiate(document.inlay_hint)
	s.token_options = tokens
	refresh := client.workspace.semantic_tokens.refresh_support
	if refresh && tokens.provider != none {
		s.refresh[token_refresh] = Subscription{}
	}
	if document.diagnostic == none {
		versioned := document.diagnostic_push.version_support
		s.documents.publisher = &DiagnosticPublisher{ versioned: versioned }
	} else if client.workspace.diagnostics.refresh_support {
		s.refresh[diagnostic_refresh] = Subscription{}
	}
	if client.workspace.inlay_hint.refresh_support {
		s.refresh[hint_refresh] = Subscription{}
	}
	s.lenses = params.lenses()
	lenses := s.lenses.provider()
	commands := if s.lenses.runnables() {
		lsp.ExecuteCommandOptions{}
	} else {
		none
	}
	if lenses != none && client.workspace.code_lens.refresh_support {
		s.refresh[lens_refresh] = Subscription{}
	}
	base := client.negotiate(params.formatting(s.formatter != none))
	s.documents.symbols.deferred = base.workspace_symbols.resolve_provider
	s.documents.encoding = base.position_encoding
	s.format_on_save = base.text_document_sync.save_edits
	return ServerCapabilities{
		...base
		inlay_hints:     lsp.ResolveProvider{s.inlay_fields.deferred()}
		code_lens:       lenses
		execute_command: commands
		semantic_tokens: tokens.provider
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
	mut d := &s.documents
	before := d.workspace_version()
	d.synchronize(note) or {
		message := lsp.LogMessage{ message: '${note.method}: ${err.msg()}' }
		return Notification{'window/logMessage', rpc.Payload.from(message)}
	}
	if s.refresh.len == 0 { return Silent{} }
	scope := d.refresh_scope(before) or { return Silent{} }
	return s.refresh.changed(scope)
}
