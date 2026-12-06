module server

import modules.formatting { DocumentFormatter, Selection }
import modules.hir { Span }
import modules.lsp { FormattingParams, InputRange, RangeFormattingParams }
import modules.rpc { Fault, Payload }
import modules.task { Control }
import modules.text { Encoding }
import modules.vfs { View }

const range_formatting_method = 'textDocument/rangeFormatting'
const formatting_methods = ['textDocument/formatting', range_formatting_method]!

struct FormatDocument {
	formatter DocumentFormatter
	range     ?InputRange
}

fn (mut s Session) format_document(request Call) !Action {
	formatter := s.formatter or {
		return Fault{.method_not_found, 'formatting is unavailable'}
	}
	mut range := ?InputRange(none)
	uri := if request.method == range_formatting_method {
		params := request.arguments[RangeFormattingParams]()!
		range = params.range
		params.text_document.uri
	} else {
		params := request.arguments[FormattingParams]()!
		params.text_document.uri
	}
	return s.documents.execute(request, uri, FormatDocument{formatter, range})
}

fn (op FormatDocument) execute(view View, encoding Encoding,
	control Control) !Payload {
	span := if range := op.range {
		range.span(view.text, encoding)!
	} else {
		Span{0, view.text.content.len}
	}
	selection := Selection{span, view.text}
	changes := selection.format(view.uri, op.formatter, control) or {
		return Fault{.request_failed, err.msg()}
	}
	edits := lsp.TextEdit.replacements(view.text, changes, encoding)!
	return Payload.from(edits)
}
