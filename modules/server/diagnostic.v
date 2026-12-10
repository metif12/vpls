module server

import modules.analysis { Project }
import modules.lsp {
	DiagnosticReport,
	DocumentVersion,
	PublishDiagnosticsParams,
	WorkspaceDocumentReport,
}
import modules.rpc { ArrayOutput, Frame, Notification, Payload }
import modules.resolve { SemanticDiagnostic }
import modules.project { ModuleSet }
import modules.task { Control }
import modules.vfs { FileId, View }

type DiagnosticContext = &Project | &WorkspaceRead

fn (context DiagnosticContext) project(view View) ?&Project {
	if context is &Project { return context }
	read := context as &WorkspaceRead
	if read.graph.membership(view.uri).contexts > 1 { return none }
	return read.focus(view) or { none }
}

fn (mut s Session) diagnostic(request Call) !Payload {
	params := request.arguments[lsp.DiagnosticParams]()!
	mut d := &s.documents
	view := d.view(params.text_document.uri)!
	read := d.workspace() or { WorkspaceRead{ documents: d } }
	previous := params.previous_result_id or { '' }
	report := d.report(view, &read, previous)!
	s.refresh.observe(diagnostic_refresh, .document)
	return Payload.from(report)
}

fn (mut d Documents) report(view View, context DiagnosticContext,
	previous string) !DiagnosticReport {
	input := d.files.inspect(view)!
	snapshot := context.project(view)
	d.files.poll(0)!
	scope := if context is &Project { 'w' } else { 'd' }
	revision := if p := snapshot { p.declarations_at } else { u64(0) }
	structure := d.projects.structure
	id := '${scope}${int(view.id)}:${input.changed_at}:${revision}:${structure}'
	if id == previous { return DiagnosticReport.new(id, none) }
	file := input.file(mut d.files)!
	issues := if p := snapshot {
		p.diagnostics(view.id, file)!
	} else {
		[]SemanticDiagnostic{}
	}
	return DiagnosticReport.full(file, d.encoding, id, issues)
}

fn (d &Documents) publications(at WorkspaceVersion) ?&DiagnosticPublisher {
	p := d.publisher?
	if p.checked == ?WorkspaceVersion(at) { return none }
	if d.store.open_count() == 0 && p.withdrawn.len == 0 { return none }
	return p
}

struct Publication {
	uri       string
	version   ?i32
	result_id string
}

struct DiagnosticPublisher {
	versioned bool
mut:
	sent      map[FileId]Publication
	withdrawn []string
	checked   ?WorkspaceVersion
}

fn (mut p DiagnosticPublisher) withdraw(id FileId) {
	p.checked = none
	prior := p.sent[id] or { return }
	p.withdrawn << prior.uri
	p.sent.delete(id)
}

fn (mut p DiagnosticPublisher) update(mut documents Documents,
	mut wire Outbox) ! {
	for p.withdrawn.len > 0 {
		if documents.files.checkpoint(0) { return }
		clear := PublishDiagnosticsParams{p.withdrawn.last(), none, []}
		wire.send(Notification.packet(lsp.publish_diagnostics, clear))!
		p.withdrawn.delete_last()
	}
	if documents.store.open_count() > 0 {
		p.publish(mut documents, mut wire)!
	}
	documents.trim()
	if documents.files.checkpoint(0) { return }
	p.checked = documents.workspace_version()
}

fn (mut p DiagnosticPublisher) publish(mut documents Documents,
	mut wire Outbox) ! {
	read := documents.workspace() or {
		WorkspaceRead{ documents: documents }
	}
	for id in documents.store.open_files() {
		if documents.files.checkpoint(0) { return }
		if id in documents.lost { continue }
		view := documents.store.view(id)!
		uri := documents.store.document_uri(id)!
		version := if p.versioned { view.version } else { none }
		prior := p.sent[id]
		previous := if prior.version == version { prior.result_id } else { '' }
		report := documents.report(view, &read, previous) or {
			if documents.files.checkpoint(0) { return }
			detail := 'diagnostics for ${uri}: ${err}'
			log := lsp.LogMessage{ message: detail }
			wire.send(Notification.packet('window/logMessage', log))!
			continue
		}
		items := report.items or { continue }
		params := PublishDiagnosticsParams{uri, version, items}
		packet := Notification.packet(lsp.publish_diagnostics, params)
		if documents.files.checkpoint(0) { return }
		wire.send(packet)!
		p.sent[id] = Publication{uri, version, report.result_id}
	}
}

fn (mut s Session) workspace_diagnostics(request Call) !Payload {
	params := request.arguments[lsp.WorkspaceDiagnosticParams]()!
	mut d := &s.documents
	read := d.workspace()!
	stream := ReportStream.open(request.RequestContext, params.progress())
	mut reports := DiagnosticReports{ stream: stream }
	for prior in params.previous { reports.previous[prior.uri] = prior.value }
	s.refresh.observe(diagnostic_refresh, .workspace | .document)
	return reports.pull(read)
}

const diagnostic_batch_size = 32

struct ReportStream {
	Control
	frame Frame
mut:
	output    &Outbox
	remaining int
}

fn ReportStream.open(context RequestContext, frame ?Frame) ?&ReportStream {
	return &ReportStream{context.Control, frame?, context.output?, 1}
}

fn (mut s ReportStream) flush(mut items ArrayOutput) ! {
	if items.buffer.len == 0 { return }
	parts := s.frame.fragments(items.finish())
	s.poll(0)!
	s.output.send(...parts)!
	s.remaining = diagnostic_batch_size
}

struct DiagnosticReports {
mut:
	stream   ?&ReportStream
	previous map[string]string
	items    ArrayOutput
}

fn (mut r DiagnosticReports) pull(read WorkspaceRead) !Payload {
	mut d := read.documents
	graph := read.graph
	mut groups := [][]string{len: graph.contexts.len}
	mut sets := []ModuleSet{cap: groups.len}
	mut individual := []string{}
	for uri in graph.local {
		slot := graph.membership(uri).context() or {
			individual << uri
			continue
		}
		if groups[slot].len == 0 { sets << graph.contexts[slot].modules }
		groups[slot] << uri
	}
	read.load(sets)!
	for id in d.store.open_files() {
		uri := d.store.uri(id)!
		if !graph.local.includes(uri) { individual << uri }
	}
	r.collect(individual, &read, mut d)!
	for slot, uris in groups {
		if uris.len == 0 { continue }
		modules := graph.contexts[slot].modules
		snapshot := d.build(modules, none)!
		r.collect(uris, snapshot, mut d)!
	}
	empty := DiagnosticReport.new('', [])
	for uri, _ in r.previous {
		d.files.poll(0)!
		document := DocumentVersion{ uri: uri }
		r.write(WorkspaceDocumentReport{document, empty})!
	}
	if mut stream := r.stream { stream.flush(mut r.items)! }
	return r.items.finish().field('items')
}

fn (mut r DiagnosticReports) collect(uris []string, context DiagnosticContext,
	mut documents Documents) ! {
	for uri in uris {
		view := documents.view(uri)!
		key := documents.store.document_uri(view.id)!
		report := documents.report(view, context, r.previous[key])!
		document := DocumentVersion{key, view.version}
		r.write(WorkspaceDocumentReport{document, report})!
		r.previous.delete(key)
	}
}

fn (mut r DiagnosticReports) write(item WorkspaceDocumentReport) ! {
	r.items.write(item)
	mut stream := r.stream or { return }
	stream.remaining--
	if stream.remaining > 0 && !r.items.full() { return }
	stream.flush(mut r.items)!
}
