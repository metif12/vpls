module server

import modules.analysis { File }
import modules.lsp { SelectionRange, SelectionRangeParams, SelectionRanges }
import modules.rpc { Fault, Request, Response }
import modules.text { Range }

fn (mut s Session) selection_ranges(request Request) Response {
	fault := Fault{.invalid_params, 'expected selection range parameters'}
	payload := request.params or {
		return Response.failure(request.id, fault)
	}
	params := payload.decode[SelectionRangeParams]() or {
		return Response.failure(request.id, fault)
	}
	analyzed := s.analysis(params.text_document.uri) or {
		return Response.failure(request.id, err)
	}
	report := s.selection_report(analyzed.file, params) or {
		return Response.failure(request.id, err)
	}
	return Response.success(request.id, report)
}

fn (s &Session) selection_report(file &File,
	params SelectionRangeParams) !SelectionRanges {
	encoding := s.documents.encoding
	mut offsets := []int{cap: params.positions.len}
	for point in params.positions {
		position := point.position() or {
			return Fault{.invalid_params, err.msg()}
		}
		offset := file.text.offset(position, encoding) or {
			return Fault{.invalid_params, err.msg()}
		}
		offsets << offset
	}
	selected := file.selections(offsets)!
	mut ranges := []SelectionRange{cap: selected.ranges.len}
	for item in selected.ranges {
		start := file.text.position(item.start, encoding)!
		end := file.text.position(item.end, encoding)!
		ranges << SelectionRange{Range{start, end}, item.parent}
	}
	return SelectionRanges{ranges, selected.leaves}
}
