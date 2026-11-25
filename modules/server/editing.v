module server

import modules.analysis { Completions, CompletionQuery, RenameTarget }
import modules.lexer { Identifier }
import modules.vfs { View }
import modules.lsp { PositionParams, TextEdit }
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
	query := CompletionQuery.at(source, point.offset, control) or {
		control.check()!
		return Payload.from(lsp.CompletionList{})
	}
	found := s.documents.complete(query, point.view)!
	range := source.range(found.range, s.documents.encoding)!
	offset := found.range.start
	input := source.view.text.content
	escaped := offset < input.len && input[offset] == `@`
	report := s.completion_options.report(found, range, escaped)
	return Payload.from(report)
}

fn (mut d Documents) complete(query CompletionQuery, view View) !Completions {
	limit := 128
	project := d.project(view) or {
		d.files.check()!
		local := query.complete(none, limit)!
		if local.candidates.len > 0 { return local }
		return err
	}
	return query.complete(project, limit)
}

fn (mut s Session) code_actions(request Request) !Payload {
	params := request.arguments[lsp.CodeActionParams]()!
	mut actions := []lsp.CodeAction{}
	if !s.quick_fixes || !params.context.quickfixes() {
		return Payload.from(actions)
	}
	view := s.documents.view(params.text_document.uri)!
	version := view.version or { return Payload.from(actions) }
	encoding := s.documents.encoding
	span := params.range.span(view.text, encoding)!
	file := s.documents.files.parse(view, .file)!
	fixes := file.closing_delimiters(span, s.documents.files.Control)!
	if fixes.len == 0 { return Payload.from(actions) }
	mut edits := []TextEdit{cap: fixes.len}
	for fix in fixes {
		selection := view.text.range(fix.at, fix.at, encoding)!
		edits << TextEdit{selection, fix.byte.ascii_str()}
	}
	doc := lsp.EditDocument{view.uri, version}
	change := lsp.TextDocumentEdit{doc, edits}
	edit := lsp.WorkspaceEdit{[change]}
	title := if fixes.len == 1 {
		"Insert '${edits[0].new_text}'"
	} else {
		'Insert missing closing delimiters'
	}
	actions << lsp.CodeAction{ title: title, edit: edit }
	return Payload.from(actions)
}
