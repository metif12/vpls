module lsp

import modules.text { Range }

pub const syntax_diagnostics = 'vpl.syntax'

pub struct DiagnosticOptions {
pub:
	identifier              string = syntax_diagnostics
	inter_file_dependencies bool @[json: 'interFileDependencies']
	workspace_diagnostics   bool @[json: 'workspaceDiagnostics']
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
	source   string = 'vpl'
	message  string
}

pub struct FullDiagnosticReport {
pub:
	kind      string = 'full'
	result_id string @[json: 'resultId']
	items     []Diagnostic
}

pub struct UnchangedDiagnosticReport {
pub:
	kind      string = 'unchanged'
	result_id string @[json: 'resultId']
}
