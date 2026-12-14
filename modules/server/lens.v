module server

import modules.analysis { Outline, OutlineMode, Symbol }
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

fn FileLenses.from(session &Session, view View,
	has_entries bool) FileLenses {
	options := session.lenses
	local := FileLenses{view, options, .ordinary}
	if !has_entries { return local }
	if !options.runnables() && !options.references_to(.function) {
		return local
	}
	source := session.documents.workspace_source
	run := source.run_file(view.uri) or { return local }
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

fn (f &FileLenses) encode(outline Outline,
	mut documents Documents) !Payload {
	all := f.locations != ''
	count := if all { outline.items.len } else { outline.entries.len }
	mut uri := ''
	if f.runnables() && f.entry != .ordinary {
		if doc := documents.target(f.View, .editor) { uri = doc.uri }
	}
	run, debug := f.run, f.debug
	title := if f.entry == .test { 'Run test' } else { 'Run' }
	file := FileAnchor{f.id, f.revision}
	impl := LensData{file, .implementation}
	ref := LensData{file, .reference}
	mut cursor := f.text.cursor(documents.encoding)
	mut output := ArrayOutput{}
	for i in 0 .. count {
		documents.files.poll(i)!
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

fn FileLenses.list(mut session Session, request Call) !Payload {
	params := request.arguments[lsp.DocumentParams]()!
	if session.lenses.provider() == none {
		return Payload.from([]DeferredLens[Range]{})
	}
	mut d := &session.documents
	view := d.view(params.text_document.uri)!
	all := session.lenses.locations != ''
	mode := if all { OutlineMode.full } else { .entries }
	outline := d.files.symbols(view, mode)!
	file := FileLenses.from(session, view, outline.entries.len > 0)
	report := file.encode(outline, mut d)!
	session.refresh.observe(lens_refresh, .document)
	return report
}

fn FileLenses.resolve(mut session Session, request Call) !Payload {
	lens := request.arguments[DeferredLens[lsp.InputRange]]()!
	invalid := Fault{.invalid_params, 'invalid code lens'}
	range := lens.range.range() or { return invalid }
	data := lens.data or { return request.params or { return invalid } }
	mut d := &session.documents
	view := d.snapshot(data.source)!
	offset := view.text.offset(range.start, d.encoding) or { return invalid }
	outline := d.files.symbols(view, .full)!
	row := outline.at(offset) or { return invalid }
	file := FileLenses.from(session, view, row.role == .test)
	if !file.offers(row, data.kind) { return invalid }
	source := d.files.source(view)!
	if source.range(row.selection, d.encoding)! != range { return invalid }
	document := d.target(view, .editor)!
	point := DocumentPosition{source, offset, d}
	hits := match data.kind {
		.implementation { point.implementations[Location]()! }
		.reference {
			query := point.resolve()!
			query.references(.uses)!
		}
	}
	targets := LensLocations{document.uri, range.start, hits}
	command := session.lenses.locations
	return Payload.from(targets.lens(command, data.kind, range))
}

fn FileLenses.execute(mut session Session, request Call) !Payload {
	params := request.arguments[lsp.ExecuteRunnableParams]()!
	allowed := session.lenses.runnables()
	if !allowed || params.command != lsp.resolve_runnable {
		return Fault{.invalid_params, 'unknown command'}
	}
	mut d := &session.documents
	anchor := params.arguments[0]
	stale := Fault{.content_modified, 'runnable document has changed'}
	id := d.store.id(anchor.uri) or { return stale }
	view := d.snapshot(FileAnchor{id, anchor.revision})!
	document := d.target(view, .disk)!
	run := d.workspace_source.run_file(view.uri) or {
		return Fault{.request_failed, err.msg()}
	}
	outline := d.files.symbols(view, .entries)!
	invalid := Fault{.invalid_params, 'invalid runnable target'}
	row := outline.at(anchor.offset) or { return invalid }
	if row.role != DeclarationRole.entry(run.mode) { return invalid }
	invocation := run.invocation(row.name)
	return Payload.from(lsp.RunPlan{invocation, document})
}
