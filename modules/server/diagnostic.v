module server

import modules.analysis { Project }
import modules.lsp {
	DiagnosticReport,
	DocumentVersion,
	PublishDiagnosticsParams,
	WorkspaceDocumentReport,
}
import modules.project { ModuleInputs }
import modules.rpc { ArrayOutput, Notification, Payload, Request }
import modules.resolve { SemanticDiagnostic }
import modules.vfs { FileId, View }

type DiagnosticContext = &Project | &WorkspaceRead

fn (context DiagnosticContext) project(view View, mut d Documents) ?&Project {
	if context is &Project { return context }
	read := context as &WorkspaceRead
	if read.graph.membership(view.uri).contexts > 1 { return none }
	return read.focus(view, mut d) or { none }
}

fn (mut s Session) diagnostic(request Request) !Payload {
	params := request.arguments[lsp.DiagnosticParams]()!
	params.validate()!
	mut d := &s.documents
	view := d.view(params.text_document.uri)!
	read := d.workspace() or { WorkspaceRead{} }
	previous := params.previous_result_id or { '' }
	report := d.report(view, &read, previous)!
	s.refresh.observe(diagnostic_refresh, .document)
	return Payload.from(report)
}

fn (mut d Documents) report(view View, context DiagnosticContext,
	previous string) !DiagnosticReport {
	input := d.files.inspect(view)!
	snapshot := context.project(view, mut d)
	d.files.check()!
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

fn (mut p DiagnosticPublisher) update(mut d Documents, mut wire Connection) ! {
	for p.withdrawn.len > 0 {
		if d.files.checkpoint(0) { return }
		clear := PublishDiagnosticsParams{p.withdrawn.last(), none, []}
		wire.send(Notification.packet(lsp.publish_diagnostics, clear))!
		p.withdrawn.delete_last()
	}
	if d.store.open_count() > 0 { p.publish(mut d, mut wire)! }
	d.trim()
	if !d.files.checkpoint(0) { p.checked = d.workspace_version() }
}

fn (mut p DiagnosticPublisher) publish(mut d Documents, mut wire Connection) ! {
	read := d.workspace() or { WorkspaceRead{} }
	for id in d.store.open_files() {
		if d.files.checkpoint(0) { return }
		if id in d.lost { continue }
		view := d.store.view(id)!
		uri := d.store.document_uri(id)!
		version := if p.versioned { view.version } else { none }
		prior := p.sent[id]
		previous := if prior.version == version { prior.result_id } else { '' }
		report := d.report(view, &read, previous) or {
			if d.files.checkpoint(0) { return }
			detail := 'diagnostics for ${uri}: ${err}'
			log := lsp.LogMessage{ message: detail }
			wire.send(Notification.packet('window/logMessage', log))!
			continue
		}
		items := report.items or { continue }
		params := PublishDiagnosticsParams{uri, version, items}
		packet := Notification.packet(lsp.publish_diagnostics, params)
		if d.files.checkpoint(0) { return }
		wire.send(packet)!
		p.sent[id] = Publication{uri, version, report.result_id}
	}
}

fn (mut s Session) workspace_diagnostics(request Request) !Payload {
	params := request.arguments[lsp.WorkspaceDiagnosticParams]()!
	params.validate()!
	mut d := &s.documents
	read := d.workspace()!
	mut reports := DiagnosticReports{}
	for prior in params.previous { reports.previous[prior.uri] = prior.value }
	result := reports.pull(read, mut d)!
	s.refresh.observe(diagnostic_refresh, .workspace | .document)
	return result
}

struct DiagnosticGroup {
mut:
	uris   []string
	inputs ModuleInputs
}

struct DiagnosticReports {
mut:
	previous map[string]string
	items    ArrayOutput
}

fn (mut r DiagnosticReports) pull(read WorkspaceRead,
	mut d Documents) !Payload {
	graph := read.graph
	mut groups := map[int]DiagnosticGroup{}
	mut individual := []string{}
	for uri in graph.local {
		slot := graph.membership(uri).context() or {
			individual << uri
			continue
		}
		groups[slot].uris << uri
	}
	for slot, mut group in groups {
		group.inputs = read.bind(graph.contexts[slot].modules, mut d)!
	}
	d.files.seed(read.files)
	for id in d.store.open_files() {
		uri := d.store.uri(id)!
		if !graph.local.includes(uri) { individual << uri }
	}
	for uri in individual { r.document(uri, &read, mut d)! }
	for _, group in groups {
		snapshot := d.projects.workspace(group.inputs, none)!
		for uri in group.uris { r.document(uri, snapshot, mut d)! }
	}
	empty := DiagnosticReport.new('', [])
	for uri, _ in r.previous {
		d.files.check()!
		document := DocumentVersion{ uri: uri }
		r.items.write(WorkspaceDocumentReport{document, empty})
	}
	return r.items.finish().field('items')
}

fn (mut r DiagnosticReports) document(uri string, context DiagnosticContext,
	mut d Documents) ! {
	view := d.view(uri)!
	key := d.store.document_uri(view.id)!
	report := d.report(view, context, r.previous[key])!
	document := DocumentVersion{key, view.version}
	r.items.write(WorkspaceDocumentReport{document, report})
	r.previous.delete(key)
}
