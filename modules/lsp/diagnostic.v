module lsp

import modules.text { Range, Encoding, Snapshot }
import modules.resolve
import modules.analysis { File }

pub const diagnostic_identifier = 'vpls'

pub struct DiagnosticOptions {
pub:
	identifier              string = diagnostic_identifier
	inter_file_dependencies bool   = true @[json: 'interFileDependencies']
	workspace_diagnostics   bool          @[json: 'workspaceDiagnostics']
}

fn DiagnosticOptions.negotiate(client &ClientCapabilities) ?DiagnosticOptions {
	_ := client.text_document.diagnostic?
	return DiagnosticOptions{}
}

pub struct DiagnosticParams {
pub:
	text_document      DocumentIdentifier @[json: 'textDocument'; required]
	identifier         ?string
	previous_result_id ?string @[json: 'previousResultId']
}

pub struct Diagnostic {
pub:
	range    Range
	severity int = 1
	code     string
	source   string = 'vpls'
	message  string
}

pub struct FullDiagnosticReport {
pub:
	kind      string = 'full'
	result_id string @[json: 'resultId']
	items     []Diagnostic
}

pub fn FullDiagnosticReport.from(file &File, encoding Encoding, id string,
	semantic []resolve.SemanticDiagnostic) !FullDiagnosticReport {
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
	return FullDiagnosticReport{ result_id: id, items: items }
}

pub struct UnchangedDiagnosticReport {
pub:
	kind      string = 'unchanged'
	result_id string @[json: 'resultId']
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
