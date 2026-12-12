module lsp

import modules.text { Range, Encoding, PositionCursor }
import json2
import modules.rpc { Frame, Id, Notification }
import modules.resolve
import modules.analysis { CheckedFile }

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
		return error('unknown diagnostic identifier')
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

pub fn Diagnostic.collect(file &CheckedFile, enc Encoding) ![]Diagnostic {
	semantic := file.issues
	count := file.syntax.lexical.len + file.syntax.diagnostics.len
	mut report := DiagnosticSource{
		cursor: file.text.cursor(enc)
		items:  []Diagnostic{cap: count + semantic.len}
	}
	report.append('lexer', file.syntax.lexical)!
	report.append('parser', file.syntax.diagnostics)!
	report.append('semantic', semantic)!
	return report.items
}

pub struct WorkspaceDocumentReport {
	DocumentVersion
	DiagnosticReport
}

struct DiagnosticSource {
mut:
	cursor PositionCursor @[required]
	items  []Diagnostic
}

fn (mut s DiagnosticSource) append[T](domain string, issues []T) ! {
	for issue in issues {
		code := '${domain}.${issue.code}'
		range := s.cursor.range_at(issue.start, issue.end)!
		message := $if T is resolve.SemanticDiagnostic {
			issue.message
		} $else {
			issue.message()
		}
		s.items << Diagnostic{ range: range, code: code, message: message }
	}
}
