module server

import modules.text { Replacement }
import modules.analysis {
	CompletionQuery,
	Declaration,
	Project,
	RenameTarget,
}
import modules.lexer { Identifier }
import modules.hir { Span }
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

fn (p DocumentPosition) rename_target() !RenameBinding {
	mut documents := p.documents
	if binding := p.Source.local(p.offset, documents.files.Control) {
		parsed := documents.files.parse(p.view, .file)!
		return binding.prepare_rename(parsed, documents.files.Control) or {
			return Fault{.request_failed, err.msg()}
		}
	}
	query := p.resolve()!
	missing := Fault{.request_failed, 'no declaration at rename position'}
	target := query.target(query.site(.symbol)) or { return missing }
	if target.member == none { return target }
	decls := target.declarations()!
	if decls.len == 0 { return missing }
	if decls.len > 1 {
		return Fault{.request_failed, 'generic member has multiple targets'}
	}
	return WorkspaceDeclaration{decls[0], query, target.range, none}
}

fn (mut s Session) prepare_rename(request Call) !Payload {
	point := s.position(request.arguments[PositionParams]()!)!
	selected := point.rename_target()!
	if selected is WorkspaceDeclaration {
		selected.check_rename() or { return Fault{.request_failed, err.msg()} }
	}
	range := point.Source.range(selected.range, s.documents.encoding)!
	content := point.view.text.content
	name := selected.range.text(content)
	return Payload.from(lsp.PrepareRenameResult{range, name})
}

fn (mut s Session) rename(request Call) !Payload {
	params := request.arguments[lsp.RenameParams]()!
	name := Identifier.new(params.new_name) or {
		return Fault{.invalid_params, err.msg()}
	}
	point := s.position(params.PositionParams)!
	target := point.rename_target()!
	if target is WorkspaceDeclaration {
		plan := target.rename(name) or {
			if err is Fault { return err }
			return Fault{.request_failed, err.msg()}
		}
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

fn (mut r WorkspaceRename) record(found analysis.References) ! {
	for group in found.by_file() {
		file := group[0].file
		ranges := group.map(it.range)
		prior := r.files[file] or { FileRename{ranges, 0} }
		if prior.ranges != ranges { return error('conflicting rename edits') }
		r.files[file] = FileRename{ranges, prior.contexts + 1}
	}
}

fn (decl WorkspaceDeclaration) rename(name Identifier) !WorkspaceRename {
	mut documents := decl.at.documents
	mut plan := WorkspaceRename{ name: name }
	read := documents.workspace()!
	builds := decl.builds(read)!
	for i in 0 .. builds.len {
		project := builds.project(i)!
		edits := project.rename(decl.symbol, name)!
		plan.record(edits)!
	}
	documents.files.poll(0)!
	if decl.range !in plan.files[decl.at.file].ranges {
		return Fault{.request_failed, 'unverified rename site'}
	}
	origin := documents.store.uri(decl.at.file)!
	detached := origin !in read.graph.files
	for id, edit in plan.files {
		uri := documents.store.uri(id)!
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
	mut workspace := WorkspaceEdit.new(s.versioned_edits)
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
		workspace.add(document, edits)
	}
	return Payload.from(workspace)
}

fn (mut s Session) completion(request Call) !Payload {
	params := request.arguments[lsp.CompletionParams]()!
	point := s.position(params.PositionParams)!

	source := point.Source
	if path := source.module_path_at(point.offset) {
		return Payload.from(s.module_paths(point, path)!)
	}
	control := request.Control
	query := CompletionQuery.at(source, point.offset, control) or {
		control.poll(0)!
		return Payload.from(lsp.CompletionList{})
	}
	return Payload.from(s.completions(query)!)
}

fn (mut s Session) resolve_completion(request Call) !Payload {
	invalid := Fault{.invalid_params, 'invalid completion item'}
	payload := request.params or { return invalid }
	mut item := payload.decode[lsp.CompletionItem]() or { return invalid }
	anchor := item.data or { return payload }
	mut d := &s.documents
	view := d.snapshot(anchor.source)!
	source := d.files.source(view)!
	stale := Fault{.content_modified, 'completion declaration has changed'}
	offset, control := anchor.offset, d.files.Control
	decl := if origin := anchor.import_from {
		at := CompletionQuery.at(source, offset, control) or {
			return stale_import
		}
		s.resolve_import(at, origin, mut item)!
	} else {
		source.declaration_at(offset) or { return stale }
	}
	item.describe(decl, s.completion_options, .resolve)
	return Payload.from(item)
}

const completion_limit = 128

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
		if kind == lsp.quickfix {
			actions << s.import_fixes(view, selection)!
		}
		span := kind.scope(selection, view.text.content.len)
		fixes := d.action_edits(view, kind, span)!
		anchor := ActionAnchor{file, span.start, span.end}
		action := kind.offer(fixes, anchor) or { continue }
		if options.resolve_provider {
			actions << action
			continue
		}
		edit := s.action_edit(view, fixes)!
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
	fixes := d.action_edits(view, action.kind, span)!
	offer := action.kind.offer(fixes, data) or { return invalid }
	if offer.title != action.title { return invalid }
	edit := s.action_edit(view, fixes)!
	return Payload.from(CodeAction{ ...offer, edit: edit })
}

fn (mut d Documents) action_edits(view View, kind lsp.ActionKind,
	span Span) ![]Replacement {
	if kind == lsp.organize_imports {
		if d.files.imports(view)!.paths.len == 0 { return [] }
		file := d.files.parse(view, .file)!
		snapshot := d.project(view) or {
			d.files.poll(0)!
			return []
		}
		return snapshot.organize_imports(view.id, &file)
	}
	return d.files.delimiter_fix(view, span)
}

fn (mut s Session) action_edit(view View,
	fixes []Replacement) !WorkspaceEdit {
	mut d := &s.documents
	document := d.target(view, .editor)!
	edits := TextEdit.replacements(view.text, fixes, d.encoding)!
	mut workspace := WorkspaceEdit.new(s.versioned_edits)
	workspace.add(document, edits)
	return workspace
}
