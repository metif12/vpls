module server

import modules.analysis { Outline, Symbol }
import modules.hir { DeclarationRole }
import modules.lsp {
	CodeLens,
	DeferredLens,
	FileAnchor,
	LensData,
	LensKind,
	LensLocations,
	LensOptions,
	Location,
	RunnableAnchor,
}
import modules.rpc { ArrayOutput, Fault, Payload }
import modules.text { Range }
import modules.vfs { View }

struct FileLenses {
	View
	LensOptions
	entry DeclarationRole
}

fn (s &Session) file_lenses(view View, has_entries bool) FileLenses {
	options := s.lenses
	local := FileLenses{view, options, .ordinary}
	if !has_entries { return local }
	if !options.runnables() && !options.references_to(.function) {
		return local
	}
	run := s.documents.workspace_source.run_file(view.uri) or { return local }
	return FileLenses{view, options, DeclarationRole.entry(run.mode)}
}

fn (f &FileLenses) offers(row Symbol, kind LensKind) bool {
	if row.name == '_' || f.locations == '' { return false }
	if kind == .implementation {
		return f.display.implementations && row.role == .contract
	}
	if row.role == .test && f.entry == .test { return false }
	return f.references_to(row.kind)
}

fn (f &FileLenses) encode(outline Outline, mut d Documents) !Payload {
	all := f.locations != ''
	count := if all { outline.items.len } else { outline.entries.len }
	mut uri := ''
	if f.runnables() && f.entry != .ordinary {
		if doc := d.target(f.View, .editor) { uri = doc.uri }
	}
	run, debug := f.run, f.debug
	title := if f.entry == .test { 'Run test' } else { 'Run' }
	file := FileAnchor{f.id, f.revision}
	impl := LensData{file, .implementation}
	ref := LensData{file, .reference}
	mut cursor := f.text.cursor(d.encoding)
	mut output := ArrayOutput{}
	for i in 0 .. count {
		if d.files.checkpoint(i) { return error('request cancelled') }
		slot := if all { i } else { outline.entries[i] }
		row := outline.items[slot]
		launch := row.role == f.entry && uri != ''
		contract := f.offers(row, .implementation)
		uses := f.offers(row, .reference)
		if !launch && !contract && !uses { continue }
		name := row.selection
		range := cursor.range(name.start, name.end)!
		if range.start.line != range.end.line { continue }
		if contract { output.write(DeferredLens[Range]{range, impl}) }
		if uses { output.write(DeferredLens[Range]{range, ref}) }
		if !launch { continue }
		anchor := RunnableAnchor{uri, f.revision, name.start}
		if run != '' { output.write(CodeLens.new(range, title, run, anchor)) }
		if debug != '' {
			lens := CodeLens.new(range, 'Debug', debug, anchor)
			output.write(lens)
		}
	}
	return output.finish()
}

fn (mut s Session) code_lenses(request Call) !Payload {
	params := request.arguments[lsp.DocumentParams]()!
	if s.lenses.provider() == none {
		return Payload.from([]DeferredLens[Range]{})
	}
	mut d := &s.documents
	view := d.view(params.text_document.uri)!
	entries_only := s.lenses.locations == ''
	outline := d.files.symbols(view, entries_only: entries_only)!
	file := s.file_lenses(view, outline.entries.len > 0)
	report := file.encode(outline, mut d)!
	s.refresh.observe(lens_refresh, .document)
	return report
}

fn (mut s Session) resolve_lens(request Call) !Payload {
	lens := request.arguments[DeferredLens[lsp.InputRange]]()!
	invalid := Fault{.invalid_params, 'invalid code lens'}
	range := lens.range.range() or { return invalid }
	data := lens.data or { return request.params or { return invalid } }
	mut d := &s.documents
	view := d.snapshot(data.source)!
	offset := view.text.offset(range.start, d.encoding) or { return invalid }
	outline := d.files.symbols(view)!
	row := outline.at(offset) or { return invalid }
	file := s.file_lenses(view, row.role == .test)
	if !file.offers(row, data.kind) { return invalid }
	source := d.files.source(view)!
	if source.range(row.selection, d.encoding)! != range { return invalid }
	document := d.target(view, .editor)!
	point := DocumentPosition{source, offset, d.encoding}
	hits := match data.kind {
		.implementation { point.implementations[Location](mut d)! }
		.reference {
			query := point.resolve(mut d)!
			query.references(false, mut d)!
		}
	}
	targets := LensLocations{document.uri, range.start, hits}
	return Payload.from(targets.lens(s.lenses.locations, data.kind, range))
}

fn (mut s Session) execute_command(request Call) !Payload {
	params := request.arguments[lsp.ExecuteRunnableParams]()!
	if !s.lenses.runnables() || params.command != lsp.resolve_runnable {
		return Fault{.invalid_params, 'unknown command'}
	}
	plan := s.documents.run_plan(params.arguments[0])!
	return Payload.from(plan)
}

fn (mut d Documents) run_plan(anchor RunnableAnchor) !lsp.RunPlan {
	stale := Fault{.content_modified, 'runnable document has changed'}
	id := d.store.id(anchor.uri) or { return stale }
	view := d.snapshot(FileAnchor{id, anchor.revision})!
	document := d.target(view, .disk)!
	run := d.workspace_source.run_file(view.uri) or {
		return Fault{.request_failed, err.msg()}
	}
	outline := d.files.symbols(view, entries_only: true)!
	invalid := Fault{.invalid_params, 'invalid runnable target'}
	row := outline.at(anchor.offset) or { return invalid }
	if row.role != DeclarationRole.entry(run.mode) { return invalid }
	invocation := run.invocation(row.name)
	return lsp.RunPlan{invocation, document}
}
