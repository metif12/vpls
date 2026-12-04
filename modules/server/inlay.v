module server

import modules.hir { Span }
import modules.lsp { FileAnchor, HintFields, HintFormat, InlayHint, LinkedHint }
import modules.vfs { View }
import modules.rpc { ArrayOutput, Fault, Payload }

fn (mut s Session) hint_format(view View, fields HintFields) !HintFormat {
	project := s.documents.project(view)!
	return HintFormat{
		project:  project
		encoding: s.documents.encoding
		markup:   s.hover_format
		fields:   fields
	}
}

fn (mut s Session) inlay_hints(request Call) !Payload {
	params := request.arguments[lsp.DocumentRangeParams]()!
	mut d := &s.documents
	view := d.view(params.text_document.uri)!
	span := params.range.span(view.text, d.encoding)!
	mut result := ArrayOutput{}
	if span.start == span.end { return result.finish() }
	fields := s.inlay_fields
	mut format := s.hint_format(view, fields)!
	hints := format.project.inlay_hints(view.id, span)!
	s.refresh.observe(hint_refresh, .document)
	anchor := FileAnchor{view.id, view.revision}
	data := if fields.deferred() { ?FileAnchor(anchor) } else { none }
	mut cursor := view.text.cursor(d.encoding)
	result.reserve[InlayHint](hints.len)
	for i, hint in hints {
		if request.checkpoint(i) { return error('request cancelled') }
		at := cursor.advance(hint.offset)!
		if !fields.has(.parts) {
			result.write(InlayHint.at(hint, at))
			continue
		}
		result.write(format.linked(hint, at, data)!)
	}
	return result.finish()
}

fn (mut s Session) resolve_inlay(request Call) !Payload {
	invalid := Fault{.invalid_params, 'invalid inlay hint'}
	payload := request.params or { return invalid }
	prior := payload.decode[LinkedHint]() or { return invalid }
	anchor := prior.data or { return payload }
	if !s.inlay_fields.deferred() { return invalid }
	mut d := &s.documents
	view := d.snapshot(anchor)!
	offset := view.text.offset(prior.position, d.encoding) or { return invalid }
	if offset == view.text.content.len { return invalid }
	position := view.text.position(offset, d.encoding)!
	if position != prior.position { return invalid }
	mut format := s.hint_format(view, lsp.complete_hint)!
	span := Span{offset, offset + 1}
	for hint in format.project.inlay_hints(view.id, span)! {
		item := format.linked(hint, position, anchor)!
		if item.data == none || !prior.accepts(item) { continue }
		return Payload.from(item)
	}
	return Fault{.content_modified, 'inlay hint has changed'}
}
