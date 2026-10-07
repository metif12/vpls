module server

import modules.analysis
import modules.lsp
import modules.rpc { Fault, Request, Response }
import modules.text { Encoding, Range }
import modules.vfs { FileId, View }

struct Analyzed {
	file      &analysis.File
	result_id string
}

fn (a Analyzed) report(encoding Encoding) !lsp.FullDiagnosticReport {
	diagnostics := a.file.diagnostics()
	mut items := []lsp.Diagnostic{cap: diagnostics.len}
	for diagnostic in diagnostics {
		start := a.file.text.position(diagnostic.start, encoding)!
		end := a.file.text.position(diagnostic.end, encoding)!
		items << lsp.Diagnostic{
			range:   Range{start, end}
			code:    diagnostic.code
			message: diagnostic.message
		}
	}
	return lsp.FullDiagnosticReport{ result_id: a.result_id, items: items }
}

fn (mut d Documents) analyze(view View) !Analyzed {
	if cached := d.analyses[view.id] {
		if voidptr(cached.file.text) == voidptr(view.text) {
			return cached
		}
	}
	file := analysis.File.new(view.text)!
	result_id := '${int(view.id)}:${view.revision}'
	result := Analyzed{file, result_id}
	if view.version != none {
		d.analyses[view.id] = result
	}
	return result
}

fn (mut d Documents) forget(id FileId) {
	d.symbols.remove(id)
	if id !in d.analyses {
		return
	}
	d.analyses[id] = none
	d.analyses.delete(id)
}

fn (s &Session) document(uri string) !View {
	return s.documents.view(uri) or {
		if err is Fault {
			return err
		}
		return Fault{.invalid_params, err.msg()}
	}
}

fn (mut s Session) analysis(uri string) !Analyzed {
	view := s.document(uri)!
	return s.documents.analyze(view)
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
		report := lsp.UnchangedDiagnosticReport{ result_id: analyzed.result_id }
		return Response.success(request.id, report)
	}
	report := analyzed.report(s.documents.encoding) or {
		return Response.failure(request.id, err)
	}
	return Response.success(request.id, report)
}
