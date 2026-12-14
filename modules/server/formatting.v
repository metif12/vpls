module server

import modules.formatting { Selection, TypedLine, DocumentFormatter }
import modules.hir { Span }
import modules.lsp {
	FormattingParams,
	InputRange,
	RangeFormattingParams,
	RangesFormattingParams,
	WillSaveParams,
}
import modules.rpc { Fault, Payload, Response, Id }
import modules.text { Encoding }
import modules.vfs { View }

type FormatHandler = fn (mut Session, Call) !Action

const before_save_method = 'textDocument/willSaveWaitUntil'
const save_disabled = Fault{.method_not_found, 'save formatting is disabled'}
const external_formats = map[string]FormatHandler{
	'textDocument/formatting':       DocumentJob.request[FormattingParams]
	'textDocument/rangeFormatting':  DocumentJob.request[RangeFormattingParams]
	'textDocument/rangesFormatting': DocumentJob.request[RangesFormattingParams]
	before_save_method:              DocumentJob.request[WillSaveParams]
}

struct DocumentJob {
	Registration
	id        Id
	anchor    lsp.FileAnchor
	formatter DocumentFormatter
	ranges    ?[]InputRange
}

fn DocumentJob.request[T](mut session Session, call Call) !Action {
	formatter := session.formatter or {
		return Fault{.method_not_found, 'formatting is unavailable'}
	}
	$if T is lsp.WillSaveParams {
		if !session.format_on_save { return save_disabled }
	}
	params := call.arguments[T]()!
	mut ranges := ?[]InputRange(none)
	$if T is lsp.RangeFormattingParams {
		ranges = [params.range]
	} $else $if T is lsp.RangesFormattingParams {
		ranges = params.ranges
	}
	mut d := &session.documents
	uri := params.text_document.uri
	id := $if T is lsp.WillSaveParams {
		d.open_target(uri, none)!
	} $else {
		d.file(uri)!
	}
	d.synchronized(id)!
	revision := d.store.visible_revision()
	anchor := lsp.FileAnchor{id, revision}
	registration := call.background or {
		Registration{ Control: call.Control }
	}
	job := DocumentJob{registration, call.id, anchor, formatter, ranges}
	if call.background != none { return job }
	view := d.store.view(id)!
	return Response{call.id, job.execute(view, d.encoding)!}
}

fn DocumentJob.on_type(mut s Session, request Call) !Payload {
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

fn (job DocumentJob) validate(session &Session) ! {
	if session.state != .running || job.checkpoint(0) {
		return request_cancelled
	}
	session.documents.validate(job.anchor)!
}

fn (job DocumentJob) run(view View, encoding Encoding, mut inbox Mailbox) {
	response := if data := job.execute(view, encoding) {
		Response{job.id, data}
	} else {
		Response.failure(job.id, err)
	}
	inbox.put(response, 0)
}

fn (op DocumentJob) execute(view View, encoding Encoding) !Payload {
	source := view.text
	ranges := op.ranges or { []InputRange{} }
	mut spans := []Span{cap: ranges.len}
	for i, range in ranges {
		op.poll(i)!
		spans << range.span(source, encoding)!
	}
	if op.ranges == none { spans << Span{0, source.content.len} }
	selection := Selection.within(source, mut spans)
	changes := selection.format(view.uri, op.formatter, op.Control) or {
		return Fault{.request_failed, err.msg()}
	}
	edits := lsp.TextEdit.replacements(source, changes, encoding)!
	return Payload.from(edits)
}

struct ActiveJob {
	DocumentJob
	worker thread
mut:
	failure ?IError
}

fn (mut job ActiveJob) check(session &Session) {
	if job.failure != none { return }
	job.validate(session) or {
		job.failure = err
		if mut token := job.token { token.cancel() }
	}
}
