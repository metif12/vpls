module server

import modules.lsp { CodeLens, RunnableAnchor, RunnableCommand }
import modules.rpc { ArrayOutput, Fault, Payload, Request }

fn (mut s Session) code_lenses(request Request) !Payload {
	params := request.arguments[lsp.DocumentParams]()!
	mut output := ArrayOutput{}
	if s.runnable_command == '' { return output.finish() }
	mut d := &s.documents
	view := d.view(params.text_document.uri)!
	run := d.workspace_source.run_file(view.uri) or { return output.finish() }
	targets := d.files.runnables(view)!
	if targets.sites.len == 0 { return output.finish() }
	document := d.target(view, .editor) or { return output.finish() }
	title := if run.mode == .test { 'Run test' } else { 'Run' }
	mut cursor := view.text.cursor(d.encoding)
	for i, site in targets.sites {
		if d.files.checkpoint(i) { return error('request cancelled') }
		if site.id != run.mode { continue }
		name := site.selection
		anchor := RunnableAnchor{document.uri, view.revision, name.start}
		range := cursor.range(name.start, name.end)!
		command := RunnableCommand{title, s.runnable_command, [anchor]!}
		output.write(CodeLens{range, command})
	}
	return output.finish()
}

fn (mut s Session) execute_command(request Request) !Payload {
	params := request.arguments[lsp.ExecuteRunnableParams]()!
	if s.runnable_command == '' || params.command != lsp.resolve_runnable {
		return Fault{.invalid_params, 'unknown command'}
	}
	plan := s.documents.run_plan(params.arguments[0])!
	return Payload.from(plan)
}

fn (mut d Documents) run_plan(anchor RunnableAnchor) !lsp.RunPlan {
	stale := Fault{.content_modified, 'runnable document has changed'}
	id := d.store.id(anchor.uri) or { return stale }
	view := d.snapshot(id, anchor.revision)!
	document := d.target(view, .disk)!
	run := d.workspace_source.run_file(view.uri) or {
		return Fault{.request_failed, err.msg()}
	}
	targets := d.files.runnables(view)!
	name := targets.at(anchor.offset, run.mode) or {
		return Fault{.invalid_params, 'invalid runnable target'}
	}
	invocation := run.invocation(name.text(view.text.content))
	return lsp.RunPlan{invocation, document}
}
