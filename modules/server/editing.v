module server

import modules.analysis {
	Completions,
	CompletionQuery,
	Declaration,
	Delimiters,
	Project,
	RenameTarget,
}
import modules.lexer { Identifier }
import modules.hir { Span }
import modules.text { Range }
import modules.vfs { FileId, View }
import modules.lsp {
	ActionAnchor,
	CodeAction,
	FileAnchor,
	PositionParams,
	TextEdit,
	WorkspaceEdit,
}
import modules.rpc { Fault, Payload }

type RenameBinding = WorkspaceDeclaration | analysis.RenameTarget

fn (p DocumentPosition) rename_target(mut d Documents) !RenameBinding {
	if binding := p.Source.local(p.offset, d.files.Control) {
		parsed := d.files.parse(p.view, .file)!
		return binding.prepare_rename(parsed, d.files.Control) or {
			return Fault{.request_failed, err.msg()}
		}
	}
	query := p.resolve(mut d)!
	target := query.declaration() or {
		return Fault{.request_failed, 'no declaration at rename position'}
	}
	return target
}

fn (mut s Session) prepare_rename(request Call) !Payload {
	params := request.arguments[PositionParams]()!
	point := s.position(params)!
	selected := point.rename_target(mut s.documents)!
	if selected is WorkspaceDeclaration {
		selected.check_rename() or { return Fault{.request_failed, err.msg()} }
	}
	range := point.Source.range(selected.range, point.encoding)!
	content := point.view.text.content
	name := selected.range.text(content)
	return Payload.from(lsp.PrepareRenameResult{range, name})
}

fn (mut s Session) rename(request Call) !Payload {
	params := request.arguments[lsp.RenameParams]()!
	name := Identifier.new(params.new_name) or {
		return Fault{.invalid_params, err.msg()}
	}
	point := s.position(params)!
	target := point.rename_target(mut s.documents)!
	if target is WorkspaceDeclaration {
		plan := target.rename(name, mut s.documents)!
		return s.rename_edit(plan)
	}
	local := target as RenameTarget
	ranges := local.edits(name) or { return Fault{.request_failed, err.msg()} }
	change := FileRename{ ranges: ranges }
	files := {
		point.view.id: change
	}
	return s.rename_edit(WorkspaceRename{name, files})
}

struct FileRename {
	ranges   []Span
	contexts int = 1
}

struct WorkspaceRename {
	name Identifier
mut:
	files map[FileId]FileRename
}

fn (mut r WorkspaceRename) collect(project &Project, decl Declaration) ! {
	found := project.rename(decl.symbol, r.name)!
	for group in found.by_file() {
		file := group[0].file
		ranges := group.map(it.range)
		prior := r.files[file] or { FileRename{ranges, 0} }
		if prior.ranges != ranges { return error('conflicting rename edits') }
		r.files[file] = FileRename{ranges, prior.contexts + 1}
	}
}

fn (decl WorkspaceDeclaration) rename(name Identifier,
	mut d Documents) !WorkspaceRename {
	mut plan := WorkspaceRename{ name: name }
	read := d.workspace()!
	decl.search(read, mut d, mut plan) or {
		if err is Fault { return err }
		return Fault{.request_failed, err.msg()}
	}
	if decl.range !in plan.files[decl.at.file].ranges {
		return Fault{.request_failed, 'unverified rename site'}
	}
	origin := d.store.uri(decl.at.file)!
	detached := origin !in read.graph.files
	for id, edit in plan.files {
		uri := d.store.uri(id)!
		extra := detached && decl.at.project.source(id) != none
		expected := read.graph.membership(uri).contexts + int(extra)
		if edit.contexts != expected {
			return Fault{.request_failed, 'conflicting workspace contexts'}
		}
	}
	return plan
}

fn (mut s Session) rename_edit(plan WorkspaceRename) !Payload {
	encoding := s.documents.encoding
	mut documents := []lsp.TextDocumentEdit{}
	mut changes := map[string][]TextEdit{}
	for id, change in plan.files {
		ranges := change.ranges
		view := s.documents.project_view(id)!
		document := s.documents.target(view, .editor)!
		mut edits := []TextEdit{cap: ranges.len}
		mut cursor := view.text.cursor(encoding)
		for span in ranges {
			range := cursor.range(span.start, span.end)!
			edits << TextEdit{range, plan.name.text}
		}
		if !s.versioned_edits {
			changes[document.uri] = edits
			continue
		}
		documents << lsp.TextDocumentEdit{document, edits}
	}
	if !s.versioned_edits { return Payload.from(lsp.SimpleWorkspaceEdit{changes}) }
	return Payload.from(WorkspaceEdit{documents})
}

fn (mut s Session) completion(request Call) !Payload {
	fault := Fault{.invalid_params, 'expected completion parameters'}
	params := request.arguments[lsp.CompletionParams]()!
	params.validate() or { return fault }
	point := s.position(params)!

	source := point.Source
	control := request.Control
	query := CompletionQuery.at(source, point.offset, control) or {
		control.check()!
		return Payload.from(lsp.CompletionList{})
	}
	found := s.documents.complete(query)!
	range := source.range(found.range, point.encoding)!
	report := s.completion_options.report(found, range)
	return Payload.from(report)
}

fn (mut s Session) resolve_completion(request Call) !Payload {
	invalid := Fault{.invalid_params, 'invalid completion item'}
	payload := request.params or { return invalid }
	mut item := payload.decode[lsp.CompletionItem]() or { return invalid }
	anchor := item.data or { return payload }
	d := &s.documents
	view := d.snapshot(anchor.source)!
	stale := Fault{.content_modified, 'completion declaration has changed'}
	source := s.documents.files.source(view)!
	decl := source.declaration(anchor.ordinal, anchor.slot) or { return stale }
	item.describe(decl, s.completion_options, .resolve)
	return Payload.from(item)
}

fn (mut d Documents) complete(query CompletionQuery) !Completions {
	limit := 128
	project := d.project(query.view) or {
		d.files.check()!
		local := query.complete(none, limit)!
		if local.candidates.len > 0 { return local }
		return err
	}
	return query.complete(project, limit)
}

fn (mut s Session) code_actions(request Call) !Payload {
	params := request.arguments[lsp.CodeActionParams]()!
	mut actions := []CodeAction{}
	options := s.action_options
	kinds := params.context.requested(options.kinds)
	if kinds.len == 0 { return Payload.from(actions) }
	mut d := &s.documents
	uri := d.uri(params.text_document.uri)!
	id := d.store.id(uri) or { return Payload.from(actions) }
	if !d.store.is_open(id) { return Payload.from(actions) }
	view := d.project_view(id)!
	selection := params.range.span(view.text, d.encoding)!
	file := FileAnchor{view.id, view.revision}
	for kind in kinds {
		span := kind.scope(selection, view.text.content.len)
		fixes := d.files.delimiter_fix(view, span)!
		anchor := ActionAnchor{file, span.start, span.end}
		action := CodeAction.repair(kind, fixes, anchor) or { continue }
		if options.resolve_provider {
			actions << action
			continue
		}
		edit := d.delimiter_edit(view, fixes)!
		actions << CodeAction{ ...action, edit: edit, data: none }
	}
	return Payload.from(actions)
}

fn (mut s Session) resolve_action(request Call) !Payload {
	action := request.arguments[CodeAction]()!
	invalid := Fault{.invalid_params, 'invalid code action'}
	options := s.action_options
	if !options.resolve_provider { return invalid }
	if action.kind !in options.kinds { return invalid }
	data := action.data or { return invalid }
	mut d := &s.documents
	view := d.snapshot(data.source)!
	if view.version == none { return invalid }
	span := Span{data.start, data.end}
	view.text.range(span.start, span.end, .utf8) or { return invalid }
	if action.kind.scope(span, view.text.content.len) != span { return invalid }
	fixes := d.files.delimiter_fix(view, span)!
	offer := CodeAction.repair(action.kind, fixes, data) or { return invalid }
	if offer.title != action.title { return invalid }
	edit := d.delimiter_edit(view, fixes)!
	return Payload.from(CodeAction{ ...offer, edit: edit })
}

fn (mut d Documents) delimiter_edit(view View, fixes Delimiters) !WorkspaceEdit {
	document := d.target(view, .editor)!
	mut edits := []TextEdit{cap: fixes.len}
	mut cursor := view.text.cursor(d.encoding)
	for fix in fixes {
		point := cursor.advance(fix.at)!
		range := Range{point, point}
		edits << TextEdit{range, fix.text}
	}
	change := lsp.TextDocumentEdit{document, edits}
	return WorkspaceEdit{[change]}
}
