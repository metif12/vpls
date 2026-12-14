module server

import modules.hir { Span }
import modules.analysis { Inlay }
import modules.lsp { FileAnchor, HintFormat, InlayHint, LinkedHint }
import modules.vfs { View }
import modules.rpc { ArrayOutput, Fault, Payload }

struct InlayQuery {
	hints []Inlay
mut:
	format HintFormat
}

fn InlayQuery.read(mut s Session, view View, span Span) !InlayQuery {
	project := s.documents.project(view)!
	hints := project.inlay_hints(view.id, span)!
	format := HintFormat{
		project:  project
		encoding: s.documents.encoding
		markup:   s.hover_format
		fields:   s.inlay_fields
	}
	return InlayQuery{hints, format}
}

fn InlayQuery.list(mut s Session, request Call) !Payload {
	params := request.arguments[lsp.DocumentRangeParams]()!
	mut d := &s.documents
	view := d.view(params.text_document.uri)!
	span := params.range.span(view.text, d.encoding)!
	mut result := ArrayOutput{}
	if span.start == span.end { return result.finish() }
	mut query := InlayQuery.read(mut s, view, span)!
	anchor := FileAnchor{view.id, view.revision}
	fields := s.inlay_fields
	data := if fields.deferred() { ?FileAnchor(anchor) } else { none }
	s.refresh.observe(hint_refresh, .document)
	mut cursor := view.text.cursor(d.encoding)
	result.reserve[InlayHint](query.hints.len)
	for i, hint in query.hints {
		request.poll(i)!
		at := cursor.advance(hint.offset)!
		if !fields.has(.parts) {
			result.write(InlayHint.at(hint, at))
			continue
		}
		result.write(query.format.linked(hint, at, data)!)
	}
	return result.finish()
}

fn InlayQuery.resolve(mut s Session, request Call) !Payload {
	invalid := Fault{.invalid_params, 'invalid inlay hint'}
	payload := request.params or { return invalid }
	prior := payload.decode[LinkedHint]() or { return invalid }
	anchor := prior.data or { return payload }
	if !s.inlay_fields.deferred() { return invalid }
	mut d := &s.documents
	view := d.snapshot(anchor)!
	point := prior.position
	offset := view.text.offset(point, d.encoding) or { return invalid }
	if offset == view.text.content.len { return invalid }
	if view.text.position(offset, d.encoding)! != point { return invalid }
	span := Span{offset, offset + 1}
	query := InlayQuery.read(mut s, view, span)!
	mut format := HintFormat{ ...query.format, fields: lsp.complete_hint }
	for hint in query.hints {
		item := format.linked(hint, point, anchor)!
		if item.data == none || !prior.accepts(item) { continue }
		return Payload.from(item)
	}
	return Fault{.content_modified, 'inlay hint has changed'}
}
