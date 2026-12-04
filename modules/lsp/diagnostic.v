module lsp

import modules.text { Range, Encoding, Snapshot }
import json2
import modules.rpc { Fault, Frame, Id, Notification }
import modules.resolve
import modules.analysis { File }

pub const diagnostic_identifier = 'vpls'
pub const publish_diagnostics = 'textDocument/publishDiagnostics'

pub struct DiagnosticOptions {
pub:
	identifier              string = diagnostic_identifier
	inter_file_dependencies bool   = true @[json: 'interFileDependencies']
	workspace_diagnostics   bool   = true @[json: 'workspaceDiagnostics']
}

fn DiagnosticOptions.negotiate(client &ClientCapabilities) ?DiagnosticOptions {
	_ := client.text_document.diagnostic?
	return DiagnosticOptions{}
}

pub struct DiagnosticRegistration {
	identifier ?string
}

pub fn (p DiagnosticRegistration) validate() ! {
	identifier := p.identifier or { return }
	if identifier != diagnostic_identifier {
		return Fault{.invalid_params, 'unknown diagnostic identifier'}
	}
}

pub struct DiagnosticParams {
	DiagnosticRegistration
pub:
	text_document      DocumentIdentifier @[json: 'textDocument'; required]
	previous_result_id ?string            @[json: 'previousResultId']
}

pub struct WorkspaceDiagnosticParams {
	DiagnosticRegistration
pub:
	previous []PreviousResultId @[json: 'previousResultIds'; required]
	partial  ?Id                @[json: 'partialResultToken']
}

pub fn (p WorkspaceDiagnosticParams) progress() ?Frame {
	token := json2.encode(p.partial?)
	params := Frame{'{"token":' + token + ',"value":{"items":', '}}'}
	return Notification.frame('$/progress', params)
}

pub struct PreviousResultId {
pub:
	uri   string @[required]
	value string @[required]
}

pub struct Diagnostic {
pub:
	range    Range
	severity int = 1
	code     string
	source   string = 'vpls'
	message  string
}

pub struct PublishDiagnosticsCapabilities {
pub:
	version_support bool @[json: 'versionSupport']
}

pub struct PublishDiagnosticsParams {
pub:
	uri         string @[required]
	version     ?i32
	diagnostics []Diagnostic @[required]
}

pub enum ReportKind {
	full
	unchanged
}

@[noinit]
pub struct DiagnosticReport {
pub:
	kind      ReportKind
	result_id string @[json: 'resultId'; omitempty]
	items     ?[]Diagnostic
}

pub fn DiagnosticReport.new(id string, items ?[]Diagnostic) DiagnosticReport {
	kind := if items == none { ReportKind.unchanged } else { ReportKind.full }
	return DiagnosticReport{kind, id, items}
}

pub fn DiagnosticReport.full(file &File, encoding Encoding, id string,
	semantic []resolve.SemanticDiagnostic) !DiagnosticReport {
	count := file.syntax.lexical.len + file.syntax.diagnostics.len
	mut items := []Diagnostic{cap: count + semantic.len}
	report := DiagnosticSource{file.text, encoding}
	report.append('lexer', file.syntax.lexical, mut items)!
	report.append('parser', file.syntax.diagnostics, mut items)!
	for issue in semantic {
		range := file.text.range(issue.start, issue.end, encoding)!
		code := 'semantic.${issue.code}'
		items << Diagnostic{ range: range, code: code, message: issue.message }
	}
	return DiagnosticReport.new(id, items)
}

pub struct WorkspaceDocumentReport {
	DocumentVersion
	DiagnosticReport
}

struct DiagnosticSource {
	text     &Snapshot
	encoding Encoding
}

fn (s DiagnosticSource) append[T](domain string, issues []T, mut items []Diagnostic) ! {
	for issue in issues {
		code := '${domain}.${issue.code}'
		range := s.text.range(issue.start, issue.end, s.encoding)!
		items << Diagnostic{ range: range, code: code, message: issue.message() }
	}
}

pub struct CodeActionCapabilities {
	literals ?LiteralCapabilities @[json: 'codeActionLiteralSupport']
}

struct LiteralCapabilities {
	kinds ValueSet[string] @[json: 'codeActionKind'; required]
}

pub struct CodeActionOptions {
pub:
	kinds []string = ['quickfix'] @[json: 'codeActionKinds']
}

fn (c CodeActionCapabilities) options(edits ?WorkspaceEditCapabilities) ?CodeActionOptions {
	if !edits?.document_changes { return none }
	values := c.literals?.kinds.value_set?
	if 'quickfix' !in values { return none }
	return CodeActionOptions{}
}

pub struct CodeActionParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
	range         InputRange         @[required]
	context       CodeActionContext  @[required]
}

pub struct CodeAction {
pub:
	title string
	kind  string = 'quickfix'
	edit  WorkspaceEdit
}

pub struct CodeActionContext {
	diagnostics []ReportedDiagnostic @[required]
pub:
	only ?[]string
}

struct ReportedDiagnostic {
	range InputRange @[required]
}

pub fn (c CodeActionContext) quickfixes() bool {
	only := c.only or { return true }
	return '' in only || 'quickfix' in only
}
