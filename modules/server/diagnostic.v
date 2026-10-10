module server

import modules.lsp { UnchangedDiagnosticReport }
import modules.rpc { Fault, Request, Response }
import modules.text { Encoding, Range }

fn (a Analyzed) report(encoding Encoding) !lsp.FullDiagnosticReport {
	diagnostics := a.file.diagnostics()
	mut items := []lsp.Diagnostic{cap: diagnostics.len}
	for diagnostic in diagnostics {
		start := a.file.text.position(diagnostic.start, encoding)!
		end := a.file.text.position(diagnostic.end, encoding)!
		item := lsp.Diagnostic{
			range:   Range{start, end}
			code:    diagnostic.code
			message: diagnostic.message
		}
		items << item
	}
	return lsp.FullDiagnosticReport{ result_id: a.result_id, items: items }
}

fn (mut s Session) diagnostic(request Request) Response {
	fault := Fault{.invalid_params, 'expected document diagnostic parameters'}
	payload := request.params or {
		return Response.failure(request.id, fault)
	}
	params := payload.decode[lsp.DiagnosticParams]() or {
		return Response.failure(request.id, fault)
	}
	identifier := params.identifier or { lsp.syntax_diagnostics }
	if identifier != lsp.syntax_diagnostics {
		return Response.failure(request.id, fault)
	}
	analyzed := s.analysis(params.text_document.uri) or {
		return Response.failure(request.id, err)
	}
	previous := params.previous_result_id or { '' }
	if previous == analyzed.result_id {
		report := UnchangedDiagnosticReport{ result_id: analyzed.result_id }
		return Response.success(request.id, report)
	}
	report := analyzed.report(s.documents.encoding) or {
		return Response.failure(request.id, err)
	}
	return Response.success(request.id, report)
}
