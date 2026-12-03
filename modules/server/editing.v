module server

import modules.analysis {
	Completions,
	CompletionQuery,
	Declaration,
	Project,
	RenameTarget,
}
import modules.lexer { Identifier }
import modules.hir { Span }
import modules.vfs { FileId }
import modules.lsp { PositionParams, TextEdit }
import modules.rpc { Fault, Payload, Request }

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

fn (mut s Session) prepare_rename(request Request) !Payload {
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

fn (mut s Session) rename(request Request) !Payload {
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
	detached := origin !in read.graph.headers
	for id, edit in plan.files {
		uri := d.store.uri(id)!
		extra := detached && decl.at.project.source(id) != none
		expected := read.graph.context_count(uri) + int(extra)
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
		uri := s.documents.store.document_uri(id)!
		mut edits := []TextEdit{cap: ranges.len}
		for span in ranges {
			range := view.text.range(span.start, span.end, encoding)!
			edits << TextEdit{range, plan.name.text}
		}
		if !s.versioned_edits {
			changes[uri] = edits
			continue
		}
		document := lsp.EditDocument{uri, view.version}
		documents << lsp.TextDocumentEdit{document, edits}
	}
	if !s.versioned_edits { return Payload.from(lsp.SimpleWorkspaceEdit{changes}) }
	return Payload.from(lsp.WorkspaceEdit{documents})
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
	found := s.documents.complete(query)!
	range := source.range(found.range, point.encoding)!
	report := s.completion_options.report(found, range)
	return Payload.from(report)
}

fn (mut s Session) resolve_completion(request Request) !Payload {
	mut item := request.arguments[lsp.CompletionItem]()!
	anchor := item.data or { return Payload.from(item) }
	d := &s.documents
	view := d.project_view(anchor.file)!
	stale := Fault{.content_modified, 'completion declaration has changed'}
	if d.store.changed_since(anchor.file, anchor.revision) { return stale }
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
	uri := s.documents.store.document_uri(view.id)!
	doc := lsp.EditDocument{uri, version}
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
