module server

import modules.analysis { Project }
import modules.lsp {
	DiagnosticReport,
	DocumentVersion,
	PublishDiagnosticsParams,
	WorkspaceDocumentReport,
}
import modules.rpc { ArrayOutput, Frame, Notification, Payload }
import modules.task { Control }
import modules.vfs { FileId, View }

struct ReportScope {
	read      &WorkspaceRead
	workspace ?&Project
}

fn (context ReportScope) project(view View) ?&Project {
	if snapshot := context.workspace { return snapshot }
	read := context.read
	if read.graph.membership(view.uri).slots.len > 1 { return none }
	return read.focus(view) or { none }
}

fn (context ReportScope) report(view View, prior string) !DiagnosticReport {
	mut d := context.read.documents
	snapshot := context.project(view)
	d.files.poll(0)!
	scope := if context.workspace != none { 'w' } else { 'd' }
	revision := if p := snapshot { p.declarations_at } else { u64(0) }
	structure := d.projects.structure
	changed := d.files.changed_at(view)
	id := '${scope}${int(view.id)}:${changed}:${revision}:${structure}'
	if id == prior { return DiagnosticReport.new(id, none) }
	file := d.files.check(view, snapshot)!
	items := lsp.Diagnostic.collect(file, d.encoding)!
	return DiagnosticReport.new(id, items)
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
	p.checked = WorkspaceVersion.of(documents)
}

fn (mut p DiagnosticPublisher) publish(mut documents Documents,
	mut wire Outbox) ! {
	read := WorkspaceRead.local(mut documents)
	scope := ReportScope{ read: &read }
	for id in documents.store.open_files() {
		if documents.files.checkpoint(0) { return }
		if id in documents.lost { continue }
		view := documents.store.view(id)!
		uri := documents.store.document_uri(id)!
		version := if p.versioned { view.version } else { none }
		prior := p.sent[id]
		previous := if prior.version == version { prior.result_id } else { '' }
		report := scope.report(view, previous) or {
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
	read &WorkspaceRead
mut:
	stream   ?&ReportStream
	previous map[string]string
	items    ArrayOutput
}

fn DiagnosticReports.document(mut session Session, request Call) !Payload {
	params := request.arguments[lsp.DiagnosticParams]()!
	mut d := &session.documents
	view := d.view(params.text_document.uri)!
	read := WorkspaceRead.local(mut d)
	previous := params.previous_result_id or { '' }
	report := ReportScope{ read: &read }.report(view, previous)!
	session.refresh.observe(diagnostic_refresh, .document)
	return Payload.from(report)
}

fn DiagnosticReports.workspace(mut session Session, request Call) !Payload {
	params := request.arguments[lsp.WorkspaceDiagnosticParams]()!
	mut d := &session.documents
	read := WorkspaceRead.open(mut d, .consumers)!
	stream := ReportStream.open(request.RequestContext, params.progress())
	mut reports := DiagnosticReports{ read: &read, stream: stream }
	for prior in params.previous {
		reports.previous[prior.uri] = prior.value
	}
	session.refresh.observe(diagnostic_refresh, .workspace | .document)
	return reports.pull()
}

fn (mut r DiagnosticReports) pull() !Payload {
	read := r.read
	mut d := read.documents
	graph := read.graph
	mut groups := map[int][]string{}
	mut individual := []string{}
	for uri in graph.local {
		slot := graph.membership(uri).context() or {
			individual << uri
			continue
		}
		groups[slot] << uri
	}
	mut slots := groups.keys()
	slots.sort()
	inputs := read.load(slots.map(graph.contexts[it]))!
	for id in d.store.open_files() {
		uri := d.store.uri(id)!
		if !graph.local.includes(uri) { individual << uri }
	}
	r.collect(individual, none)!
	for i, slot in slots {
		snapshot := d.projects.workspace(inputs[i], none)!
		r.collect(groups[slot], snapshot)!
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

fn (mut r DiagnosticReports) collect(uris []string, project ?&Project) ! {
	mut documents := r.read.documents
	scope := ReportScope{r.read, project}
	for uri in uris {
		view := documents.view(uri)!
		key := documents.store.document_uri(view.id)!
		report := scope.report(view, r.previous[key])!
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
