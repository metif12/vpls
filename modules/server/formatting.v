module server

import modules.formatting { DocumentFormatter, Selection, TypedLine }
import modules.hir { Span }
import modules.lsp {
	FormattingParams,
	InputRange,
	RangeFormattingParams,
	RangesFormattingParams,
}
import modules.rpc { Fault, Payload }
import modules.task { Control }
import modules.text { Encoding }
import modules.vfs { View }

type FormatHandler = fn (mut Session, Call) !Action

const external_formats = map[string]FormatHandler{
	'textDocument/formatting':       format_document[FormattingParams]
	'textDocument/rangeFormatting':  format_document[RangeFormattingParams]
	'textDocument/rangesFormatting': format_document[RangesFormattingParams]
}

fn (mut s Session) on_type_formatting(request Call) !Payload {
	params := request.arguments[lsp.OnTypeFormattingParams]()!
	style := params.options.indentation()!
	view := s.documents.view(params.text_document.uri)!
	encoding := s.documents.encoding
	offset := params.position.offset(view.text, encoding)!
	if formatting.Document.path(view.uri) == none { return Payload{} }
	control := request.Control
	line := TypedLine.at(view.text, offset, params.ch, control) or {
		return Payload{}
	}
	edit := s.documents.indent.edit(line, style, control) or {
		return Payload{}
	}
	range := view.text.range(edit.start, edit.end, encoding)!
	return Payload.from([lsp.TextEdit{range, edit.text}]!)
}

struct FormatDocument {
	formatter DocumentFormatter
	ranges    ?[]InputRange
}

fn format_document[T](mut s Session, request Call) !Action {
	formatter := s.formatter or {
		return Fault{.method_not_found, 'formatting is unavailable'}
	}
	params := request.arguments[T]()!
	mut ranges := ?[]InputRange(none)
	$if T is lsp.RangeFormattingParams {
		ranges = [params.range]
	} $else $if T is lsp.RangesFormattingParams {
		ranges = params.ranges
	}
	operation := FormatDocument{formatter, ranges}
	return s.documents.execute(request, params.text_document.uri, operation)
}

fn (op FormatDocument) execute(view View, encoding Encoding,
	control Control) !Payload {
	source := view.text
	ranges := op.ranges or { []InputRange{} }
	mut spans := []Span{cap: ranges.len}
	for i, range in ranges {
		control.poll(i)!
		spans << range.span(source, encoding)!
	}
	if op.ranges == none { spans << Span{0, source.content.len} }
	selection := Selection.within(source, mut spans)
	changes := selection.format(view.uri, op.formatter, control) or {
		return Fault{.request_failed, err.msg()}
	}
	edits := lsp.TextEdit.replacements(source, changes, encoding)!
	return Payload.from(edits)
}
