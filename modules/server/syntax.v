module server

import modules.analysis { File, Folding }
import modules.lsp {
	FoldingRange,
	FoldingRangeParams,
	SelectionRange,
	SelectionRangeParams,
	SelectionRanges,
	UnchangedDiagnosticReport,
}
import modules.resolve { SemanticDiagnostic }
import modules.rpc { ArrayOutput, Fault, Payload, Request }

fn (mut s Session) analysis(uri string) !File {
	view := s.documents.view(uri)!
	return s.documents.files.parse(view, .file)
}

fn (mut s Session) folding_ranges(request Request) !Payload {
	params := request.arguments[FoldingRangeParams]()!
	file := s.analysis(params.text_document.uri)!
	limit := s.fold_options.limit
	mut output := ArrayOutput{}
	if limit == 0 { return output.finish() }
	mut count := 0
	mut pending := FoldingRange{}
	for fold in file.folds()! {
		item := s.folding_range(file, fold)!
		if item.end_line <= item.start_line { continue }
		same := count > 0 && pending.start_line == item.start_line
		merge := same && s.fold_options.line_only
		if merge && item.end_line <= pending.end_line { continue }
		if merge {
			pending = item
			continue
		}
		if count == limit { break }
		if count > 0 { output.write(pending) }
		pending = item
		count++
	}
	if count > 0 { output.write(pending) }
	return output.finish()
}

fn (s &Session) folding_range(file &File, fold Folding) !FoldingRange {
	encoding := s.documents.encoding
	start := file.text.position(fold.start, encoding)!
	end := file.text.position(fold.end, encoding)!
	kind := s.fold_options.kind(fold.kind)
	lines := s.fold_options.line_only
	boundary := fold.kind == .region || end.character == 0
	keep_last := lines && (boundary || !fold.ends_line(file.text.content))
	start_column := if !lines { ?int(start.character) } else { none }
	end_column := if !lines { ?int(end.character) } else { none }
	return FoldingRange{
		start_line:      start.line
		end_line:        end.line - int(keep_last)
		start_character: start_column
		end_character:   end_column
		kind:            kind
	}
}

fn (mut s Session) selection_ranges(request Request) !Payload {
	params := request.arguments[SelectionRangeParams]()!
	file := s.analysis(params.text_document.uri)!
	encoding := s.documents.encoding
	mut offsets := []int{cap: params.positions.len}
	for point in params.positions {
		offset := point.offset(file.text, encoding) or {
			return Fault{.invalid_params, err.msg()}
		}
		offsets << offset
	}
	selected := file.selections(offsets)!
	mut ranges := []SelectionRange{cap: selected.ranges.len}
	for item in selected.ranges {
		range := file.text.range(item.start, item.end, encoding)!
		ranges << SelectionRange{range, item.parent}
	}
	return Payload.from(SelectionRanges{ranges, selected.leaves})
}

fn (mut s Session) diagnostic(request Request) !Payload {
	fault := Fault{.invalid_params, 'expected document diagnostic parameters'}
	params := request.arguments[lsp.DiagnosticParams]()!
	identifier := params.identifier or { lsp.diagnostic_identifier }
	if identifier != lsp.diagnostic_identifier {
		return fault
	}
	view := s.documents.view(params.text_document.uri)!
	file := s.documents.files.parse(view, .file)!
	project := if p := s.documents.project(view) {
		?&analysis.Project(p)
	} else {
		s.documents.files.check()!
		none
	}
	revision := if p := project { p.revision } else { u64(0) }
	local := s.documents.files.revision(view.id)
	structure := s.documents.projects.structure
	result_id := '${int(view.id)}:${local}:${revision}:${structure}'
	s.refresh.observe(diagnostic_refresh)
	previous := params.previous_result_id or { '' }
	if previous == result_id {
		report := UnchangedDiagnosticReport{ result_id: result_id }
		return Payload.from(report)
	}
	encoding := s.documents.encoding
	issues := if p := project {
		p.diagnostics(view.id, file)!
	} else {
		[]SemanticDiagnostic{}
	}
	report := lsp.FullDiagnosticReport.from(file, encoding, result_id, issues)!
	return Payload.from(report)
}
