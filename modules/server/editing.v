module server

import modules.analysis { RenameTarget }
import modules.lexer { Identifier, Kind }
import modules.lsp { CompletionItem, CompletionList, PositionParams, TextEdit }
import modules.rpc { Fault, Payload, Request }

fn (mut s Session) rename_target(params PositionParams) !RenameTarget {
	if !s.versioned_edits {
		return Fault{.request_failed, 'rename requires documentChanges support'}
	}
	point := s.position(params)!
	view := point.view
	if view.version == none {
		return Fault{.request_failed, 'rename requires an open document'}
	}
	parsed := s.documents.files.parse(view, .file)!
	control := s.documents.files.Control
	return point.Source.prepare_rename(point.offset, parsed, control) or {
		return Fault{.request_failed, err.msg()}
	}
}

fn (mut s Session) prepare_rename(request Request) !Payload {
	params := request.arguments[PositionParams]()!
	target := s.rename_target(params)!
	range := target.source.range(target.range, s.documents.encoding)!
	text := target.source.view.text.content
	placeholder := text[target.range.start..target.range.end]
	report := lsp.PrepareRenameResult{range, placeholder}
	return Payload.from(report)
}

fn (mut s Session) rename(request Request) !Payload {
	params := request.arguments[lsp.RenameParams]()!
	name := Identifier.new(params.new_name) or {
		return Fault{.invalid_params, err.msg()}
	}
	position := PositionParams{params.text_document, params.position}
	target := s.rename_target(position)!
	ranges := target.edits(name) or {
		return Fault{.request_failed, err.msg()}
	}
	mut edits := []TextEdit{cap: ranges.len}
	for span in ranges {
		range := target.source.range(span, s.documents.encoding)!
		edits << TextEdit{range, name.text}
	}
	view := s.documents.store.view(target.source.view.id)!
	if voidptr(view.text) != voidptr(target.source.view.text) {
		return Fault{.content_modified, 'rename source changed'}
	}
	version := view.version or {
		return Fault{.content_modified, 'rename document is no longer open'}
	}
	document := lsp.EditDocument{view.uri, version}
	change := lsp.TextDocumentEdit{document, edits}
	return Payload.from(lsp.WorkspaceEdit{[change]})
}

fn (mut s Session) completion(request Request) !Payload {
	fault := Fault{.invalid_params, 'expected completion parameters'}
	params := request.arguments[lsp.CompletionParams]()!
	params.validate() or { return fault }
	point := s.position(params)!

	source := point.Source
	control := s.documents.files.Control
	found := source.completions(point.offset, 128, control)!
	range := source.range(found.range, s.documents.encoding)!
	input := source.view.text.content
	escaped := found.range.start < input.len && input[found.range.start] == `@`
	mut items := []CompletionItem{cap: found.candidates.len}
	for name in found.candidates {
		keyword := Kind.word(name).is_keyword()
		spelling := if keyword || escaped { '@${name}' } else { name }
		label := if keyword { spelling } else { name }
		filter := if escaped { spelling } else { name }
		edit := TextEdit{range, label}
		items << CompletionItem{label, s.completion_kind, name, filter, edit}
	}
	return Payload.from(CompletionList{found.incomplete, items})
}
