module server

import modules.lsp { FormattingParams, TextEdit }
import modules.rpc { Fault, Payload }
import modules.task { Control }
import modules.text { Encoding }
import modules.vfs { View }

pub interface DocumentFormatter {
	format(view View, control Control) !string
}

struct FormatDocument {
	formatter DocumentFormatter
}

fn (mut s Session) format_document(request Call) !Action {
	formatter := s.formatter or {
		return Fault{.method_not_found, 'formatting is unavailable'}
	}
	params := request.arguments[FormattingParams]()!
	uri := params.text_document.uri
	operation := FormatDocument{formatter}
	return s.documents.execute(request, uri, operation)
}

fn (op FormatDocument) execute(view View, encoding Encoding,
	control Control) !Payload {
	output := op.formatter.format(view, control) or {
		return Fault{.request_failed, err.msg()}
	}
	edits := TextEdit.formatting(view.text, output, encoding)!
	return Payload.from(edits)
}
