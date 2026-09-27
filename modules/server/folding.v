module server

import modules.analysis { File, Folding }
import modules.lsp { FoldingRange, FoldingRangeParams }
import modules.rpc { Fault, Request, Response }

fn (mut s Session) folding_ranges(request Request) Response {
	fault := Fault{.invalid_params, 'expected folding range parameters'}
	payload := request.params or {
		return Response.failure(request.id, fault)
	}
	params := payload.decode[FoldingRangeParams]() or {
		return Response.failure(request.id, fault)
	}
	analyzed := s.analysis(params.text_document.uri) or {
		return Response.failure(request.id, err)
	}
	report := s.folding_report(analyzed.file) or {
		return Response.failure(request.id, err)
	}
	return Response.success(request.id, report)
}

fn (s &Session) folding_report(file &File) ![]FoldingRange {
	mut items := []FoldingRange{}
	if s.fold_options.limit == 0 {
		return items
	}
	folds := file.folds()!
	mut more := true
	for index := 0; more && index < folds.len; index++ {
		item := s.folding_range(file, folds[index])!
		more = s.fold_options.collect(mut items, item)
	}
	return items
}

fn (s &Session) folding_range(file &File, fold Folding) !FoldingRange {
	encoding := s.documents.encoding
	start := file.text.position(fold.start, encoding)!
	end := file.text.position(fold.end, encoding)!
	kind := s.fold_options.kind(fold.kind.str())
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
