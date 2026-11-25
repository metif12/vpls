module server

import modules.task { Control }
import modules.testkit.protocol
import modules.host { Workspaces }
import modules.project
import modules.lsp { DocumentIdentifier, InputPosition, PositionParams }
import modules.rpc { Codec, Notification, Payload, Response }
import modules.lexer { NameMatch, Pattern, SourceFilter }
import modules.text { Edit }
import modules.vfs { FileId, Store }
import net.urllib
import os

struct DemandFixture {
	root string
	main string
	uri  string
}

fn DemandFixture.new() !DemandFixture {
	root := os.join_path(os.temp_dir(), 'vpls-demand-${os.getpid()}')
	os.mkdir_all(root + '/dep')!
	os.mkdir_all(root + '/other')!
	os.mkdir_all(root + '/caller')!
	os.write_file(root + '/v.mod', "Module { name: 'demand' }")!
	os.write_file(root + '/dep/item.v', 'module dep\npub struct Item {}')!
	os.write_file(root + '/other/item.v', 'module other\npub struct Other {}')!
	caller := 'module caller\nimport dep\nfn caller(x dep.Item) {}'
	os.write_file(root + '/caller/item.v', caller)!
	main := 'module main\nimport dep\nfn work(x dep.Item) { y := x\n use(y) }'
	os.write_file(root + '/main.v', main)!
	url := urllib.URL{ scheme: 'file', path: root + '/main.v' }
	return DemandFixture{root, main, url.str()}
}

fn (f DemandFixture) session() !&Session {
	provider := Workspaces.system()!
	mut session := Session.new(&Store{}, provider)
	url := urllib.URL{ scheme: 'file', path: f.root }
	session.index_workspace([url.str()])!
	session.state = .running
	return session
}

fn (f DemandFixture) query(mut session Session) !ProjectPosition {
	view := session.documents.view(f.uri)!
	snapshot := view.text
	offset := snapshot.content.index('Item') or { return error('missing Item') }
	position := snapshot.position(offset, .utf16)!
	document := DocumentIdentifier{f.uri}
	line := position.line.str()
	character := position.character.str()
	point := InputPosition{line, character}
	position_params := PositionParams{document, point}
	positioned := session.position(position_params)!
	return positioned.resolve(mut session.documents)
}

fn test_catalog_keeps_unimported_symbols_without_semantic_sources() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	mut documents := &session.documents
	query := Pattern.folded('')
	control := documents.files.Control
	matches := documents.symbols.matching(query.fragments, control)!
	assert matches.len == 4
	assert documents.symbols.entries.len == 0
	assert documents.projects.cached(FileId(0)) == none
	assert documents.files.len() == 0
	assert documents.store.id(fixture.uri) == none
	rows := protocol.symbols(mut session, 'Other')!
	assert rows.len == 1
	assert rows[0].name == 'Other'
	id := documents.store.open(fixture.uri, 1, fixture.main)!
	assert documents.files.len() == 0
	current := documents.project(documents.store.view(id)!)!
	dep := documents.store.id('file://' + fixture.root + '/dep/item.v')?
	assert current.source(dep) != none
	assert documents.store.id(rows[0].location.uri) == none
	assert documents.files.len() >= documents.projects.modules().owners.len
	modules := documents.projects.modules().modules
	builtin := modules.filter(it.path.identity().ends_with('/builtin'))
	assert builtin.len == 1
}

fn test_implementation_of_concrete_type_skips_unimported_modules() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	view := session.documents.view(fixture.uri)!
	point := view.text.position(fixture.main.index('Item')?, .utf16)!
	method := protocol.DocumentMethod{ name: 'implementation' }
	reply := method.at(mut session, fixture.uri, point)
	assert (reply.outcome as Payload).to_json() == '[]'
	other := 'file://' + fixture.root + '/other/item.v'
	assert session.documents.store.id(other) == none
}

fn test_completion_keeps_semantic_projects_and_needs_no_local_world() {
	mut store := &Store{}
	root := store.set_disk('untitled:first', 'fn first() {}')!
	content := 'fn second(value int) { use(va) }'
	id := store.open('untitled:second', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	inputs := [project.Module[FileId]{'app', [root, id]}]
	session_workspace.groups = [inputs]
	session.documents.projects.structure++
	session.index_workspace([])!
	before := session.documents.project(store.view(id)!)!
	offset := content.index('va)')? + 2
	packet := '{"jsonrpc":"2.0","id":1,' +
		'"method":"textDocument/completion","params":{' +
		'"textDocument":{"uri":"untitled:second"},' +
		'"position":{"line":0,"character":${offset}}}}'
	response := session.handle(Codec{}.decode(packet)!) as Response
	report := (response.outcome as Payload).decode[lsp.CompletionList]()!
	assert report.items.map(it.label) == ['value']
	after := session.documents.projects.cached(root)?
	assert voidptr(after) == voidptr(before)
}

fn test_open_modules_keep_independent_discovery_and_project_queries() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	provider := ObservedWorkspace{Workspaces.system()!, &WorkspaceReads{}}
	mut session := Session.new(&Store{}, provider)
	mut documents := &session.documents
	first := documents.store.open(fixture.uri, 1, fixture.main)!
	other_uri := 'file://' + fixture.root + '/other/item.v'
	other_text := os.read_file(fixture.root + '/other/item.v')!
	second := documents.store.open(other_uri, 1, other_text)!
	a := documents.project(documents.store.view(first)!)!
	b := documents.project(documents.store.view(second)!)!
	reads := provider.reads.resolved.len
	assert reads == 2
	for _ in 0 .. 4 {
		assert voidptr(documents.project(documents.store.view(first)!)!) ==
			voidptr(a)
		assert voidptr(documents.project(documents.store.view(second)!)!) ==
			voidptr(b)
	}
	assert provider.reads.resolved.len == reads
	documents.store.change(other_uri, 2, [Edit{ text: other_text + '\n' }],
		.utf16)!
	current := documents.project(documents.store.view(first)!)!
	assert current.definition(first, fixture.main.index('Item')?) ==
		a.definition(first, fixture.main.index('Item')?)
	assert provider.reads.resolved.len == reads
	documents.store.close(other_uri)!
	documents.close_analysis()
	assert documents.projects.cached(second) == none
	assert documents.projects.cached(first) != none
}

fn test_import_edits_refresh_closure_and_close_restores_disk() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	mut documents := &session.documents
	id := documents.store.open(fixture.uri, 1, fixture.main)!
	before := documents.project(documents.store.view(id)!)!
	offset := fixture.main.index('Item')?
	assert before.definition(id, offset) != none
	changed := 'import other\nfn work(x other.Other) {}'
	edit := Edit{ text: changed }
	documents.store.change(fixture.uri, 2, [edit], .utf16)!
	after := documents.project(documents.store.view(id)!)!
	other := documents.store.id('file://' + fixture.root + '/other/item.v')?
	assert after.source(other) != none
	assert after.definition(id, changed.index('Other')?) != none
	documents.store.close(fixture.uri)!
	documents.close_analysis()
	closed := documents.view(fixture.uri)!
	assert closed.text.content == fixture.main
	restored := documents.project(closed)!
	assert restored.definition(closed.id, offset) != none
	assert restored.source(other) == none
}

fn test_global_references_load_callers_without_expanding_interactive_project() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	mut documents := &session.documents
	with_declarations := ReferenceOptions{true, documents.encoding}
	id := documents.store.open(fixture.uri, 1, fixture.main)!
	query := fixture.query(mut session)!
	locations := with_declarations.execute(mut documents, query)!
	assert locations.len == 3
	caller_uri := 'file://' + fixture.root + '/caller/item.v'
	assert locations.any(it.uri == caller_uri)
	assert documents.files.cached(documents.store.id(caller_uri)?) != none
	current := documents.project(documents.store.view(id)!)!
	assert current.source(id)?.view.text == query.project.source(id)?.view.text
}

fn test_loose_document_loads_real_dependencies_without_workspace_inventory() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	provider := Workspaces.system()!
	mut session := Session.new(&Store{}, provider)
	mut documents := &session.documents
	id := documents.store.open(fixture.uri, 1, fixture.main)!
	current := documents.project(documents.store.view(id)!)!
	offset := fixture.main.index('Item')?
	link := current.definition(id, offset)?
	target := current.source(link.target.symbol.owner.file)?
	assert target.view.uri == 'file://' + fixture.root + '/dep/item.v'
	assert documents.symbols.sources.len == 0
}

fn test_unrelated_unsynchronized_document_does_not_block_dependency_query() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	mut documents := &session.documents
	id := documents.store.open(fixture.uri, 1, fixture.main)!
	unrelated := 'untitled:unrelated'
	documents.store.open(unrelated, 1, 'fn unfinished(')!
	documents.lost[documents.store.id(unrelated)?] = 2
	current := documents.project(documents.store.view(id)!)!
	assert current.definition(id, fixture.main.index('Item')?) != none
	other := documents.store.id(unrelated)?
	assert documents.files.cached(other) == none
}

fn test_querying_dependency_discards_importers_from_interactive_closure() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	mut documents := &session.documents
	id := documents.store.open(fixture.uri, 1, fixture.main)!
	before := documents.project(documents.store.view(id)!)!
	dep_uri := 'file://' + fixture.root + '/dep/item.v'
	dependency := documents.store.id(dep_uri)?
	assert before.source(dependency) != none
	current := documents.project(documents.store.view(dependency)!)!
	assert current.source(id) == none
	assert current.source(dependency) != none
	assert before.source(id) != none
}

fn test_symbols_remain_available_after_switching_dependency_roots() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	fixture.query(mut session)!
	mut documents := &session.documents
	main := documents.store.id(fixture.uri)?
	previous := documents.files.cached(main)?
	dep_uri := 'file://' + fixture.root + '/dep/item.v'
	dependency := documents.store.id(dep_uri)?
	current := documents.project(documents.store.view(dependency)!)!
	assert current.source(main) == none
	assert voidptr(documents.files.cached(main)?) == voidptr(previous)
	documents.files.budget(0)
	documents.trim()
	assert documents.files.cached(main) == none
	rows := protocol.symbols(mut session, 'work')!
	assert rows.len == 1
	assert rows[0].location.uri == fixture.uri
}

fn test_reference_candidates_follow_overlays_and_share_file_queries() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	mut documents := &session.documents
	with_declarations := ReferenceOptions{true, documents.encoding}
	without_declarations := ReferenceOptions{false, documents.encoding}
	documents.store.open(fixture.uri, 1, fixture.main)!
	query := fixture.query(mut session)!
	first := with_declarations.execute(mut documents, query)!
	assert first.len == 3
	assert documents.references != none
	caller_uri := 'file://' + fixture.root + '/caller/item.v'
	assert documents.files.cached(documents.store.id(caller_uri)?) != none
	other_uri := 'file://' + fixture.root + '/other/item.v'
	content := 'import dep\nfn another(x dep.Item) {}'
	documents.store.open(other_uri, 1, content)!
	next := fixture.query(mut session)!
	second := without_declarations.execute(mut documents, next)!
	assert second.len == 3
	assert second.any(it.uri == other_uri)
	candidates := documents.reference_candidates('NeverDeclaredHere')!
	assert candidates.len == 0
	assert documents.files.cached(documents.store.id(caller_uri)?) != none
	hot := without_declarations.execute(mut documents, next)!
	assert hot.data == second.data
	documents.store.open('untitled:unrelated', 1, 'fn unrelated() {}')!
	unrelated := without_declarations.execute(mut documents, next)!
	assert unrelated.data == second.data
	documents.store.set_disk('untitled:released', 'fn unrelated() {}')!
	documents.store.remove_disk('untitled:released')
	retained := without_declarations.execute(mut documents, next)!
	assert retained.data == second.data
	assert first.len == 3
}

fn test_reference_candidates_skip_unrelated_files_and_reject_homonyms() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	mut documents := &session.documents
	with_declarations := ReferenceOptions{true, documents.encoding}
	documents.store.open(fixture.uri, 1, fixture.main)!
	os.rm(fixture.root + '/other/item.v')!
	query := fixture.query(mut session)!
	assert with_declarations.execute(mut documents, query)!.len == 3
	uri := 'file://' + fixture.root + '/other/item.v'
	content := 'module other\nstruct Item {}\nfn use(x Item) {}'
	documents.store.open(uri, 1, content)!
	updated := fixture.query(mut session)!
	found := with_declarations.execute(mut documents, updated)!
	assert found.len == 3
	assert found.all(it.uri != uri)
}

fn test_references_include_declaration_without_index_candidates() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	mut documents := &session.documents
	with_declarations := ReferenceOptions{true, documents.encoding}
	without_declarations := ReferenceOptions{false, documents.encoding}
	uri := 'file://' + fixture.root + '/other/item.v'
	view := documents.view(uri)!
	position := view.text.position(view.text.content.index('Other')?, .utf16)!
	document := DocumentIdentifier{uri}
	line := position.line.str()
	character := position.character.str()
	point := InputPosition{line, character}
	params := PositionParams{document, point}
	documents.symbols.sources.update(uri, none)
	requested := session.position(params)!
	query := requested.resolve(mut session.documents)!
	found := with_declarations.execute(mut documents, query)!
	assert found.len == 1
	assert found[0].uri == uri
	assert without_declarations.execute(mut documents, query)!.len == 0
}

fn test_reference_sync_validation_is_limited_to_candidate_dependencies() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	mut documents := &session.documents
	with_declarations := ReferenceOptions{true, documents.encoding}
	documents.store.open(fixture.uri, 1, fixture.main)!
	uri := 'file://' + fixture.root + '/other/item.v'
	documents.store.open(uri, 1, 'struct Other {}')!
	documents.lost[documents.store.id(uri)?] = 2
	query := fixture.query(mut session)!
	assert with_declarations.execute(mut documents, query)!.len == 3
	caller := 'file://' + fixture.root + '/caller/item.v'
	content := 'import dep\nfn call(x dep.Item) {}'
	documents.store.open(caller, 1, content)!
	updated := fixture.query(mut session)!
	assert with_declarations.execute(mut documents, updated)!.len == 3
	documents.lost[documents.store.id(caller)?] = 2
	if _ := with_declarations.execute(mut documents, updated) {
		assert false
	} else {
		assert err.code() == int(rpc.Code.content_modified)
	}
}

fn test_watched_files_refresh_symbols_references_and_keep_old_snapshots() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	mut documents := &session.documents
	with_declarations := ReferenceOptions{true, documents.encoding}
	session.documents.store.open(fixture.uri, 1, fixture.main)!
	before := fixture.query(mut session)!
	assert with_declarations.execute(mut documents, before)!.len == 3
	path := fixture.root + '/other/item.v'
	uri := 'file://' + path
	os.write_file(path, 'import dep\nfn added(x dep.Item) {}')!
	packet := '{"jsonrpc":"2.0","method":"workspace/didChangeWatchedFiles",' +
		'"params":{"changes":[{"uri":"' + uri + '","type":2}]}}'
	note := Codec{}.decode(packet)! as Notification
	session.synchronize(note)!
	rows := protocol.symbols(mut session, 'added')!
	assert rows.len == 1
	assert rows[0].location.uri == uri
	updated := fixture.query(mut session)!
	assert with_declarations.execute(mut documents, updated)!.len == 4
	references := before.project.references(before.file, before.offset)
	assert references.items.len == 2
	os.rm(path)!
	deleted := packet.replace('"type":2', '"type":3')
	session.synchronize(Codec{}.decode(deleted)! as Notification)!
	assert protocol.symbols(mut session, 'added')!.len == 0
	after := fixture.query(mut session)!
	assert with_declarations.execute(mut documents, after)!.len == 3
}

fn test_watch_registration_follows_client_capability_and_reports_failure() {
	provider := Workspaces.system()!
	mut session := Session.new(&Store{}, provider)
	packet := '{"jsonrpc":"2.0","id":1,"method":"initialize",' +
		'"params":{"capabilities":{"workspace":{"didChangeWatchedFiles":' +
		'{"dynamicRegistration":true}}}}}'
	session.handle(Codec{}.decode(packet)!)
	note := Notification{'initialized', none}
	action := session.handle(note) as rpc.Request
	assert action.method == 'client/registerCapability'
	encoded := Codec{}.decode(action.encode())! as rpc.Request
	params := encoded.params?.decode[lsp.RegistrationParams]()!
	assert params.registrations.len == 1
	registration := params.registrations[0]
	assert registration.method == 'workspace/didChangeWatchedFiles'
	assert registration.register_options.watchers.len == 1
	rejected := '{"jsonrpc":"2.0","id":"workspace-files",' +
		'"error":{"code":-32601,"message":"unavailable"}}'
	failure := session.handle(Codec{}.decode(rejected)!) as Notification
	assert failure.method == 'window/logMessage'
}

fn test_watched_creation_and_disk_changes_preserve_open_overlays() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	path := fixture.root + '/extra.v'
	uri := 'file://' + path
	os.write_file(path, 'struct Added {}')!
	session.refresh_workspace([lsp.FileEvent{uri, .created}])!
	assert protocol.symbols(mut session, 'Added')!.len == 1
	session.documents.store.open(uri, 12, 'struct Overlay {}')!
	os.write_file(path, 'struct Changed {}')!
	session.refresh_workspace([lsp.FileEvent{uri, .changed}])!
	assert protocol.symbols(mut session, 'Changed')!.len == 0
	assert protocol.symbols(mut session, 'Overlay')!.len == 1
	id := session.documents.store.id(uri)?
	assert session.documents.store.view(id)!.version? == 12
	session.documents.store.close(uri)!
	session.documents.close_analysis()
	assert protocol.symbols(mut session, 'Changed')!.len == 1
}

struct WorkspaceReads {
mut:
	inventories int
	directories []string
	files       []string
	resolved    []string
}

struct ObservedWorkspace {
	Workspaces
	reads &WorkspaceReads
}

fn (w ObservedWorkspace) files(roots []string) ![]string {
	mut reads := w.reads
	reads.inventories++
	return w.Workspaces.files(roots)
}

fn (w ObservedWorkspace) select(directories []string) ![]string {
	mut reads := w.reads
	reads.directories << directories
	return w.Workspaces.select(directories)
}

fn (w ObservedWorkspace) read(uri string) !string {
	mut reads := w.reads
	reads.files << uri
	return w.Workspaces.read(uri)
}

fn (w ObservedWorkspace) filter(uri string, control Control, mut scratch []u8) !SourceFilter {
	return SourceFilter.new(w.read(uri)!, control)
}

fn (w ObservedWorkspace) resolve(uris []string,
	inputs project.SourceInputs) ![]project.Workspace {
	mut reads := w.reads
	reads.resolved << uris
	loaded := w.Workspaces.resolve(uris, inputs)!
	return loaded
}

fn test_reference_discovery_preserves_loaded_queries_and_reads_only_candidates() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	provider := ObservedWorkspace{Workspaces.system()!, &WorkspaceReads{}}
	mut session := Session.new(&Store{}, provider)
	mut documents := &session.documents
	with_declarations := ReferenceOptions{true, documents.encoding}
	session.index_workspace(['file://' + fixture.root])!
	query := fixture.query(mut session)!
	mut reads := provider.reads
	reads.files.clear()
	locations := with_declarations.execute(mut documents, query)!
	caller := 'file://' + fixture.root + '/caller/item.v'
	assert locations.len == 3
	assert locations.any(it.uri == caller)
	assert reads.files == [caller]
	caller_id := session.documents.store.id(caller)?
	assert session.documents.files.cached(caller_id) != none
	snapshot := session.documents.projects.cached(query.file)?
	assert voidptr(snapshot) == voidptr(query.project)
}

fn test_summary_queries_share_parsing_and_do_not_resolve_dependencies() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	provider := ObservedWorkspace{Workspaces.system()!, &WorkspaceReads{}}
	mut session := Session.new(&Store{}, provider)
	session.state = .running
	session.index_workspace(['file://' + fixture.root])!
	mut reads := provider.reads
	assert reads.files.len == 4
	assert reads.resolved.len == 0
	assert session.documents.symbols.entries.len == 0
	reads.files.clear()
	query := 'oThEr'
	first := protocol.symbols(mut session, query)!
	assert first.len == 1
	assert first[0].name == 'Other'
	assert first[0].location.uri in reads.files
	assert reads.files.len < 4
	reads.files.clear()
	assert protocol.symbols(mut session, query)! == first
	assert reads.files.len == 0
	assert reads.resolved.len == 0
	assert session.documents.projects.cached(FileId(0)) == none
	uri := first[0].location.uri
	view := session.documents.view(uri)!
	before := session.documents.files.parse(view, .declarations)!
	protocol.symbols(mut session, query)!
	session.documents.files.source(view)!
	after := session.documents.files.cached(view.id)?
	assert voidptr(before.syntax) == voidptr(after)
}

fn test_implicit_toolchain_dependency_resolves_without_explicit_import() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	os.mkdir(fixture.root + '/builtin')!
	shadow := 'module builtin\npub fn unbuffer_stdout() {}'
	os.write_file(fixture.root + '/builtin/shadow.v', shadow)!
	mut session := fixture.session()!
	content := 'fn main() { unbuffer_stdout() }'
	mut documents := &session.documents
	id := documents.store.open(fixture.uri, 1, content)!
	current := documents.project(documents.store.view(id)!)!
	link := current.definition(id, content.index('unbuffer_stdout')?)?
	target := current.source(link.target.symbol.owner.file)?
	assert target.view.uri.ends_with('/builtin/printing.c.v')
	selection := link.target.selection
	name := target.view.text.content[selection.start..selection.end]
	assert name == 'unbuffer_stdout'
	assert documents.symbols.entries.len == 0
}

fn test_import_spelling_changes_keep_the_same_dependency_closure() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	provider := ObservedWorkspace{Workspaces.system()!, &WorkspaceReads{}}
	mut session := Session.new(&Store{}, provider)
	mut documents := &session.documents
	forms := [
		'import dep\nfn work(x dep.Item) {}',
		'import /* changed */ dep\nfn work(x dep.Item) {}',
		'import dep as api\nfn work(x api.Item) {}',
		'import dep { Item }\nfn work(x Item) {}',
	]
	id := documents.store.open(fixture.uri, 1, forms[0])!
	for index, content in forms {
		edit := Edit{ text: content }
		documents.store.change(fixture.uri, index + 2, [edit], .utf16)!
		snapshot := documents.project(documents.store.view(id)!)!
		point := content.last_index('Item')?
		assert snapshot.definition(id, point) != none
		assert provider.reads.resolved == [fixture.uri]
	}
	content := 'import other\nfn work(x other.Other) {}'
	edit := Edit{ text: content }
	documents.store.change(fixture.uri, 10, [edit], .utf16)!
	snapshot := documents.project(documents.store.view(id)!)!
	assert snapshot.definition(id, content.last_index('Other')?) != none
	assert provider.reads.resolved == [fixture.uri, fixture.uri]
}

fn test_disk_refresh_reads_only_affected_sources_and_directory() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	provider := ObservedWorkspace{Workspaces.system()!, &WorkspaceReads{}}
	mut session := Session.new(&Store{}, provider)
	session.state = .running
	root := 'file://' + fixture.root
	session.index_workspace([root])!
	mut reads := provider.reads
	reads.files.clear()
	os.write_file(fixture.root + '/main.v', 'fn changed() {}')!
	session.refresh_workspace([lsp.FileEvent{fixture.uri, .changed}])!
	assert reads.files == [fixture.uri]
	assert reads.directories.len == 0
	assert reads.inventories == 1
	reads.files.clear()
	path := fixture.root + '/other/added.v'
	uri := root + '/other/added.v'
	os.write_file(path, 'struct Added {}')!
	session.refresh_workspace([lsp.FileEvent{uri, .created}])!
	assert reads.files == [uri]
	assert reads.directories == [root + '/other']
	assert reads.inventories == 1
	assert protocol.symbols(mut session, 'Added')!.len == 1
	reads.files.clear()
	reads.directories.clear()
	os.rm(path)!
	session.refresh_workspace([lsp.FileEvent{uri, .deleted}])!
	assert reads.files.len == 0
	assert reads.directories == [root + '/other']
	assert reads.inventories == 1
	assert protocol.symbols(mut session, 'Added')!.len == 0
}

fn test_local_selection_preserves_platform_default_replacement() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	path := fixture.root + '/other/target_default.v'
	os.write_file(path, 'struct Default {}')!
	mut session := fixture.session()!
	assert protocol.symbols(mut session, 'Default')!.len == 1
	native := fixture.root + '/other/target_' + os.user_os() + '.v'
	uri := 'file://' + native
	os.write_file(native, 'struct Native {}')!
	session.refresh_workspace([lsp.FileEvent{uri, .created}])!
	assert protocol.symbols(mut session, 'Default')!.len == 0
	assert protocol.symbols(mut session, 'Native')!.len == 1
	os.rm(native)!
	session.refresh_workspace([lsp.FileEvent{uri, .deleted}])!
	assert protocol.symbols(mut session, 'Default')!.len == 1
	assert protocol.symbols(mut session, 'Native')!.len == 0
}

fn test_failed_summary_refresh_keeps_previous_catalog_and_disk_snapshot() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	before := session.documents.view(fixture.uri)!
	previous := protocol.symbols(mut session, '')!
	os.write_file(fixture.root + '/main.v', [u8(0xff)].bytestr())!
	event := lsp.FileEvent{fixture.uri, .changed}
	if _ := session.refresh_workspace([event]) {
		assert false
	}
	assert session.documents.store.view(before.id)!.text == before.text
	assert protocol.symbols(mut session, '')! == previous
}

fn test_local_selection_keeps_initial_hidden_directory_policy() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	path := fixture.root + '/.hidden'
	os.mkdir_all(path)!
	os.write_file(path + '/item.v', 'struct Hidden {}')!
	uri := 'file://' + path + '/item.v'
	session.refresh_workspace([lsp.FileEvent{uri, .created}])!
	assert protocol.symbols(mut session, 'Hidden')!.len == 0
	os.write_file(fixture.root + '/.visible.v', 'struct Visible {}')!
	visible := 'file://' + fixture.root + '/.visible.v'
	session.refresh_workspace([lsp.FileEvent{visible, .created}])!
	assert protocol.symbols(mut session, 'Visible')!.len == 1
}

fn test_compact_catalog_matches_open_symbols_with_unicode_and_containers() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	content := '/* 中😀 */ struct Container { value int\nother string }\n' +
		'fn (c Container) method() {}'
	os.write_file(fixture.root + '/main.v', content)!
	for encoding in [text.Encoding.utf8, .utf16, .utf32] {
		mut session := fixture.session()!
		session.documents.encoding = encoding
		session.index_workspace(['file://' + fixture.root])!
		before := protocol.symbols(mut session, '')!
		session.documents.store.open(fixture.uri, 1, content)!
		after := protocol.symbols(mut session, '')!
		assert after == before
	}
}

fn test_unrelated_disk_events_preserve_interactive_project() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	session.documents.store.open(fixture.uri, 1, fixture.main)!
	before := fixture.query(mut session)!
	path := fixture.root + '/other/extra.v'
	uri := 'file://' + path
	os.write_file(path, 'struct Unrelated {}')!
	session.refresh_workspace([lsp.FileEvent{uri, .created}])!
	after := fixture.query(mut session)!
	assert voidptr(before.project) == voidptr(after.project)
	assert protocol.symbols(mut session, 'Unrelated')!.len == 1
}

fn test_disk_creation_updates_previously_missing_import() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	content := 'import missing\nfn f(x missing.Item) {}'
	session.documents.store.open(fixture.uri, 1, content)!
	before := fixture.query(mut session)!
	assert before.project.definition(before.file, before.offset) == none
	os.mkdir_all(fixture.root + '/missing')!
	path := fixture.root + '/missing/item.v'
	uri := 'file://' + path
	os.write_file(path, 'module missing\npub struct Item {}')!
	session.refresh_workspace([lsp.FileEvent{uri, .created}])!
	after := fixture.query(mut session)!
	assert after.project.definition(after.file, after.offset) != none
}

fn test_catalog_updates_merge_batch_and_preserve_query_results() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	before := protocol.symbols(mut session, '')!
	mut events := []lsp.FileEvent{}
	mut added := []string{}
	for index in 0 .. 128 {
		path := fixture.root + '/other/added_${index}.v'
		os.write_file(path, 'struct Added${index} {}')!
		uri := 'file://' + path
		events << lsp.FileEvent{uri, .created}
		added << path
	}
	session.refresh_workspace(events)!
	assert protocol.symbols(mut session, 'Added')!.len == 128
	events.clear()
	for path in added {
		os.rm(path)!
		events << lsp.FileEvent{'file://' + path, .deleted}
	}
	session.refresh_workspace(events)!
	assert protocol.symbols(mut session, '')! == before
}

fn test_notifications_normalize_localhost_and_escaped_uri() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	path := fixture.root + '/other/with space.v'
	os.write_file(path, 'struct Canonical {}')!
	uri := 'file://localhost' + path.replace(' ', '%20')
	session.refresh_workspace([lsp.FileEvent{uri, .created}])!
	rows := protocol.symbols(mut session, 'Canonical')!
	assert rows.len == 1
	assert rows[0].location.uri == uri.replace('localhost', '')
	os.rm(path)!
	session.refresh_workspace([lsp.FileEvent{uri, .deleted}])!
	assert protocol.symbols(mut session, 'Canonical')!.len == 0
}

fn test_local_queries_do_not_load_dependencies_and_semantic_queries_upgrade() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	provider := ObservedWorkspace{Workspaces.system()!, &WorkspaceReads{}}
	mut session := Session.new(&Store{}, provider)
	mut documents := &session.documents
	id := documents.store.open(fixture.uri, 1, fixture.main)!
	view := documents.store.view(id)!
	point := fixture.main.last_index('y)')?
	source := documents.files.source(view)!
	query := source.local(point, documents.files.Control)?
	link := query.link
	assert link.target.selection.start == fixture.main.index('y :=')?
	assert provider.reads.resolved.len == 0
	assert documents.projects.cached(id) == none
	assert query.hover().signature() == 'variable y'
	assert query.site.occurrences(documents.files.Control)!.items.len == 2
	completion := source.completions(point + 1, 128, documents.files.Control)!
	assert completion.candidates.len == 1
	imported := DocumentPosition{source, fixture.main.index('Item')?, .utf16}
	resolved := imported.resolve(mut documents)!
	assert resolved.project.definition(id, imported.offset) != none
	assert provider.reads.resolved == [fixture.uri]
	assert documents.files.len() == documents.projects.modules().owners.len
	assert source.local(point, documents.files.Control)?.link == link
	second_uri := 'untitled:other-open'
	second := documents.store.open(second_uri, 1, 'fn spare() {}')!
	before_close := provider.reads.resolved.len
	documents.store.close(fixture.uri)!
	documents.close_analysis()
	assert provider.reads.resolved.len == before_close
	assert documents.projects.cached(id) == none
	assert documents.projects.modules().owners.len > 0
	documents.store.close(second_uri)!
	documents.close_analysis()
	assert documents.projects.modules().owners.len == 0
	assert source.local(point, documents.files.Control)?.link == link
}

fn test_untitled_document_resolves_builtin_without_inventing_a_directory() {
	provider := Workspaces.system()!
	mut session := Session.new(&Store{}, provider)
	mut documents := &session.documents
	content := 'fn main() { unbuffer_stdout() }'
	id := documents.store.open('untitled:virtual.v', 1, content)!
	view := documents.store.view(id)!
	point := content.index('unbuffer_stdout')?
	input := documents.files.source(view)!
	position := DocumentPosition{input, point, .utf16}
	query := position.resolve(mut documents)!
	link := query.project.definition(id, point)?
	source := query.project.source(link.target.symbol.owner.file)?
	assert source.view.uri.ends_with('/builtin/printing.c.v')
	assert documents.symbols.sources.len == 0
}

fn test_local_edits_reuse_declarations_without_reloading_dependencies() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	provider := ObservedWorkspace{Workspaces.system()!, &WorkspaceReads{}}
	mut session := Session.new(&Store{}, provider)
	mut documents := &session.documents
	id := documents.store.open(fixture.uri, 1, fixture.main)!
	before := fixture.query(mut session)!
	dep := documents.store.id('file://' + fixture.root + '/dep/item.v')?
	declaration := documents.files.source(documents.store.view(dep)!)!
	content := fixture.main + '\n'
	documents.store.change(fixture.uri, 2, [Edit{ text: content }], .utf16)!
	view := documents.store.view(id)!
	point := content.last_index('y)')?
	local := documents.files.source(view)!
	local.local(point, documents.files.Control)?
	cached := documents.projects.cached(id) or {
		assert false
		return
	}
	assert voidptr(cached) == voidptr(before.project)
	after := fixture.query(mut session)!
	assert after.project.definition(id, after.offset) != none
	assert provider.reads.resolved == [fixture.uri]
	current := documents.files.source(documents.store.view(dep)!)!
	assert current.view.text == declaration.view.text
	assert before.project.definition(id, before.offset) != none
}

fn test_closing_last_unrelated_document_releases_disk_project() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	query := fixture.query(mut session)!
	assert query.project.definition(query.file, query.offset) != none
	mut documents := &session.documents
	uri := 'untitled:unrelated'
	id := documents.store.open(uri, 1, 'fn spare() {}')!
	documents.store.close(uri)!
	documents.close_analysis()
	assert documents.projects.cached(FileId(0)) == none
	assert documents.projects.modules().owners.len == 0
	assert query.project.definition(query.file, query.offset) != none
	restored := fixture.query(mut session)!
	assert restored.project.definition(restored.file, restored.offset) != none
}

fn test_rootless_references_include_virtual_documents() {
	provider := Workspaces.system()!
	mut session := Session.new(&Store{}, provider)
	mut documents := &session.documents
	without_declarations := ReferenceOptions{false, documents.encoding}
	content := 'fn main() { unbuffer_stdout() }'
	uri := 'untitled:references.v'
	id := documents.store.open(uri, 1, content)!
	view := documents.store.view(id)!
	point := content.index('unbuffer_stdout')?
	input := documents.files.source(view)!
	position := DocumentPosition{input, point, .utf16}
	query := position.resolve(mut documents)!
	origin_range := view.text.position(point, .utf16)!
	end := view.text.position(point + 'unbuffer_stdout'.len, .utf16)!
	call := lsp.Location{uri, text.Range{origin_range, end}}
	expected := [call]
	actual := without_declarations.execute(mut documents, query)!
	assert actual.filter(it.uri == uri) == expected
}

fn test_discovery_never_promotes_unsaved_import_text_to_disk() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	mut documents := &session.documents
	id := documents.store.open(fixture.uri, 1, fixture.main)!
	fixture.query(mut session)!
	changed := 'import other\nfn work(x other.Other) {}'
	documents.store.change(fixture.uri, 2, [Edit{ text: changed }], .utf16)!
	current := documents.project(documents.store.view(id)!)!
	assert current.definition(id, changed.index('Other')?) != none
	documents.store.close(fixture.uri)!
	documents.close_analysis()
	reopened := documents.view(fixture.uri)!
	assert reopened.text.content == fixture.main
	assert os.read_file(fixture.root + '/main.v')! == fixture.main
	original := fixture.query(mut session)!
	link := original.project.definition(original.file, original.offset)?
	target := original.project.source(link.target.symbol.owner.file)?
	assert target.view.uri.ends_with('/dep/item.v')
}

fn test_rootless_references_keep_the_closed_requesting_module() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := Session.new(&Store{}, Workspaces.system()!)
	mut documents := &session.documents
	with_declarations := ReferenceOptions{true, documents.encoding}
	id := session.documents.store.open(fixture.uri, 1, fixture.main)!
	fixture.query(mut session)!
	session.documents.store.close(fixture.uri)!
	session.documents.close_analysis()
	query := fixture.query(mut session)!
	actual := with_declarations.execute(mut documents, query)!
	uris := actual.map(it.uri).sorted()
	expected := ['file://' + fixture.root + '/dep/item.v', fixture.uri]
	assert uris == expected.sorted()
}

struct VanishingWorkspace {
	ObservedWorkspace
	vanished string
}

fn (w VanishingWorkspace) read(uri string) !string {
	if uri == w.vanished {
		message := 'source removed during inventory'
		return error_with_code(message, os.error_code_noent)
	}
	return w.ObservedWorkspace.read(uri)
}

fn (w VanishingWorkspace) filter(uri string, control Control, mut scratch []u8) !SourceFilter {
	return SourceFilter.new(w.read(uri)!, control)
}

fn test_initialization_tolerates_files_removed_after_inventory() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	observed := ObservedWorkspace{Workspaces.system()!, &WorkspaceReads{}}
	vanished := 'file://' + fixture.root + '/other/item.v'
	provider := VanishingWorkspace{observed, vanished}
	mut session := Session.new(&Store{}, provider)
	session.index_workspace(['file://' + fixture.root])!
	assert !session.documents.symbols.contains(vanished)
	query := fixture.query(mut session)!
	assert query.project.definition(query.file, query.offset) != none
}

fn test_reference_candidates_cannot_fail_through_unrelated_manifests() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	other := fixture.root + '/other'
	content := 'module other\nfn unrelated(item int) {}'
	os.write_file(other + '/item.v', content)!
	os.write_file(other + '/v.mod', 'not a manifest')!
	mut session := fixture.session()!
	mut documents := &session.documents
	with_declarations := ReferenceOptions{true, documents.encoding}
	query := fixture.query(mut session)!
	found := with_declarations.execute(mut documents, query)!
	expected := [
		'file://' + fixture.root + '/caller/item.v',
		'file://' + fixture.root + '/dep/item.v',
		fixture.uri,
	]
	assert found.map(it.uri) == expected
	assert found.len == 3
	assert session.documents.store.id('file://' + other + '/item.v') == none
}

fn test_empty_manifest_is_a_project_boundary_for_reference_candidates() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	other := fixture.root + '/other'
	os.write_file(other + '/item.v', 'module other\nstruct Item {}')!
	os.write_file(other + '/v.mod', '')!
	mut session := fixture.session()!
	mut documents := &session.documents
	with_declarations := ReferenceOptions{true, documents.encoding}
	query := fixture.query(mut session)!
	found := with_declarations.execute(mut documents, query)!
	assert found.len == 3
	assert !found.any(it.uri == 'file://' + other + '/item.v')
}

fn test_reference_body_edits_reuse_discovery_but_new_members_revalidate() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	provider := ObservedWorkspace{Workspaces.system()!, &WorkspaceReads{}}
	mut session := Session.new(&Store{}, provider)
	mut documents := &session.documents
	with_declarations := ReferenceOptions{true, documents.encoding}
	session.index_workspace(['file://' + fixture.root])!
	mut store := session.documents.store
	store.open(fixture.uri, 1, fixture.main)!
	before := fixture.query(mut session)!
	expected := with_declarations.execute(mut documents, before)!
	assert expected.len == 3
	resolved := provider.reads.resolved.len
	edited := fixture.main + '\n// 中😀'
	store.change(fixture.uri, 2, [Edit{ text: edited }], .utf16)!
	after := fixture.query(mut session)!
	assert with_declarations.execute(mut documents, after)! == expected
	assert provider.reads.resolved.len == resolved
	uri := 'file://' + fixture.root + '/new.v'
	store.open(uri, 1, 'module main\nfn extra() {}')!
	added := fixture.query(mut session)!
	assert with_declarations.execute(mut documents, added)! == expected
	assert provider.reads.resolved.len > resolved
	changed := fixture.main.replace('import dep', 'import other as dep')
	store.change(fixture.uri, 3, [Edit{ text: changed }], .utf16)!
	retargeted := fixture.query(mut session)!
	assert with_declarations.execute(mut documents, retargeted)!.len == 0
}

fn test_reference_false_candidates_become_callers_without_uri_changes() {
	for overlay in [false, true] {
		fixture := DemandFixture.new()!
		defer { os.rmdir_all(fixture.root) or { panic(err) } }
		path := fixture.root + '/other/item.v'
		uri := 'file://' + path
		os.write_file(path, 'fn unrelated(item int) {}')!
		mut session := fixture.session()!
		mut documents := &session.documents
		with_declarations := ReferenceOptions{true, documents.encoding}
		before := fixture.query(mut session)!
		assert with_declarations.execute(mut documents, before)!.len == 3
		candidates := session.documents.reference_candidates('Item')!
		assert uri in candidates
		content := 'module other\nimport dep\nfn added(x dep.Item) {}'
		packet := '{"jsonrpc":"2.0","method":' +
			'"workspace/didChangeWatchedFiles","params":' +
			'{"changes":[{"uri":"' + uri + '","type":2}]}}'
		if overlay {
			session.documents.store.open(uri, 1, content)!
		} else {
			os.write_file(path, content)!
			note := Codec{}.decode(packet)! as Notification
			session.synchronize(note)!
		}
		after := fixture.query(mut session)!
		found := with_declarations.execute(mut documents, after)!
		expected := [
			'file://' + fixture.root + '/caller/item.v',
			'file://' + fixture.root + '/dep/item.v',
			fixture.uri,
			uri,
		]
		assert found.map(it.uri) == expected
	}
}

fn test_reference_target_positions_and_options_preserve_the_import_closure() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	provider := ObservedWorkspace{Workspaces.system()!, &WorkspaceReads{}}
	mut session := Session.new(&Store{}, provider)
	mut documents := &session.documents
	with_declarations := ReferenceOptions{true, documents.encoding}
	without_declarations := ReferenceOptions{false, documents.encoding}
	session.index_workspace(['file://' + fixture.root])!
	mut store := session.documents.store
	uri := 'file://' + fixture.root + '/dep/item.v'
	content := os.read_file(fixture.root + '/dep/item.v')!
	store.open(uri, 1, content)!
	store.open(fixture.uri, 1, fixture.main)!
	before := fixture.query(mut session)!
	expected := with_declarations.execute(mut documents, before)!
	resolved := provider.reads.resolved.len
	store.change(uri, 2, [Edit{ text: '// 中😀\n' + content }], .utf16)!
	after := fixture.query(mut session)!
	shifted := with_declarations.execute(mut documents, after)!
	assert shifted.map(it.uri) == expected.map(it.uri)
	assert shifted[1].range.start.line == expected[1].range.start.line + 1
	assert provider.reads.resolved.len == resolved
	uses := without_declarations.execute(mut documents, after)!
	assert uses.len == expected.len - 1
	assert provider.reads.resolved.len == resolved
}

fn test_reference_body_changes_replace_only_the_edited_files_sites() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	provider := ObservedWorkspace{Workspaces.system()!, &WorkspaceReads{}}
	mut session := Session.new(&Store{}, provider)
	mut documents := &session.documents
	with_declarations := ReferenceOptions{true, documents.encoding}
	session.index_workspace(['file://' + fixture.root])!
	mut store := session.documents.store
	store.open(fixture.uri, 1, fixture.main)!
	query := fixture.query(mut session)!
	before := with_declarations.execute(mut documents, query)!
	unchanged := before.filter(it.uri != fixture.uri)
	resolved := provider.reads.resolved.len
	content := fixture.main.replace('use(y)', 'use(dep.Item{})')
	store.change(fixture.uri, 2, [Edit{ text: content }], .utf16)!
	changed := fixture.query(mut session)!
	after := with_declarations.execute(mut documents, changed)!
	assert after.len == before.len + 1
	assert after.filter(it.uri != fixture.uri) == unchanged
	uses := after.filter(it.uri == fixture.uri)
	starts := [text.Position{2, 14}, text.Position{3, 9}]
	ends := [text.Position{2, 18}, text.Position{3, 13}]
	assert uses.map(it.range.start) == starts
	assert uses.map(it.range.end) == ends
	assert provider.reads.resolved.len == resolved
	store.change(fixture.uri, 3, [Edit{ text: fixture.main }], .utf16)!
	returned := fixture.query(mut session)!
	assert with_declarations.execute(mut documents, returned)! == before
	assert provider.reads.resolved.len == resolved
}

fn test_reference_visibility_changes_rebind_unchanged_consumers() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	mut documents := &session.documents
	with_declarations := ReferenceOptions{true, documents.encoding}
	mut store := session.documents.store
	uri := 'file://' + fixture.root + '/dep/item.v'
	content := 'module dep\npub struct Item {}'
	id := store.open(uri, 1, content)!
	before := session.documents.project(store.view(id)!)!
	point := content.index('Item')?
	query := ProjectPosition{before, id, point}
	assert with_declarations.execute(mut documents, query)!.len == 3
	private_text := content.replace('pub struct', 'struct')
	store.change(uri, 2, [Edit{ text: private_text }], .utf16)!
	after := session.documents.project(store.view(id)!)!
	offset := private_text.index('Item')?
	changed := ProjectPosition{after, id, offset}
	found := with_declarations.execute(mut documents, changed)!
	assert found.map(it.uri) == [uri]
	assert found[0].range.start.line == 1
	assert found[0].range.start.character == 7
	assert found[0].range.end.character == 11
}

fn test_reference_scope_is_reused_when_switching_targets_within_its_inputs() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	dep := 'module dep\npub struct Item {}\npub struct Next {}'
	consumer := '\nfn use_next(x dep.Next) {}'
	main := fixture.main + consumer
	caller_path := fixture.root + '/caller/item.v'
	caller := os.read_file(caller_path)! + consumer
	os.write_file(fixture.root + '/dep/item.v', dep)!
	os.write_file(fixture.root + '/main.v', main)!
	os.write_file(caller_path, caller)!
	provider := ObservedWorkspace{Workspaces.system()!, &WorkspaceReads{}}
	mut session := Session.new(&Store{}, provider)
	mut documents := &session.documents
	with_declarations := ReferenceOptions{true, documents.encoding}
	session.index_workspace(['file://' + fixture.root])!
	query := fixture.query(mut session)!
	assert with_declarations.execute(mut documents, query)!.len == 3
	resolved := provider.reads.resolved.len
	next := ProjectPosition{query.project, query.file, main.index('Next')?}
	found := with_declarations.execute(mut documents, next)!
	uris := [
		'file://' + caller_path,
		'file://' + fixture.root + '/dep/item.v',
		fixture.uri,
	]
	starts := [text.Position{3, 18}, text.Position{2, 11}, text.Position{4, 18}]
	ends := [text.Position{3, 22}, text.Position{2, 15}, text.Position{4, 22}]
	assert found.map(it.uri) == uris
	assert found.map(it.range.start) == starts
	assert found.map(it.range.end) == ends
	assert provider.reads.resolved.len == resolved
	assert with_declarations.execute(mut documents, query)!.len == 3
	assert provider.reads.resolved.len == resolved
	shadow_uri := 'file://' + fixture.root + '/caller/shadow.v'
	documents.store.open(shadow_uri, 1, 'module caller\nconst dep = 1')!
	shadowed := with_declarations.execute(mut documents, next)!
	assert shadowed.map(it.uri) == uris[1..]
	assert provider.reads.resolved.len > resolved
}

fn test_switching_reference_targets_rechecks_previous_false_candidates() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	dep := 'module dep\npub struct Item {}\npub struct Next {}'
	content := 'module other\nimport dep\nfn consume(x dep.Next) {}\n' +
		'fn unrelated(item int) {}'
	os.write_file(fixture.root + '/dep/item.v', dep)!
	os.write_file(fixture.root + '/other/item.v', content)!
	provider := ObservedWorkspace{Workspaces.system()!, &WorkspaceReads{}}
	mut session := Session.new(&Store{}, provider)
	mut documents := &session.documents
	with_declarations := ReferenceOptions{true, documents.encoding}
	session.index_workspace(['file://' + fixture.root])!
	query := fixture.query(mut session)!
	assert with_declarations.execute(mut documents, query)!.len == 3
	uri := 'file://' + fixture.root + '/other/item.v'
	assert uri in documents.reference_candidates('Item')!
	resolved := provider.reads.resolved.len
	dep_uri := 'file://' + fixture.root + '/dep/item.v'
	file := session.documents.store.id(dep_uri)?
	next := ProjectPosition{query.project, file, dep.index('Next')?}
	found := with_declarations.execute(mut documents, next)!
	assert found.map(it.uri) == [dep_uri, uri]
	starts := [text.Position{2, 11}, text.Position{2, 17}]
	ends := [text.Position{2, 15}, text.Position{2, 21}]
	assert found.map(it.range.start) == starts
	assert found.map(it.range.end) == ends
	assert provider.reads.resolved.len > resolved
}

fn test_symbol_filter_preserves_qualified_names_with_trivia() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	content := 'struct Thing {}\nfn Thing /* gap */ . method() {}'
	os.write_file(fixture.root + '/main.v', content)!
	mut session := fixture.session()!
	query := 'Thing.method'
	cold := protocol.symbols(mut session, query)!
	assert cold.len == 1
	assert cold[0].name == 'Thing.method'
	session.documents.store.open(fixture.uri, 1, content)!
	assert protocol.symbols(mut session, query)! == cold
}

fn test_workspace_symbol_budget_releases_summaries_and_preserves_answers() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	query := ''
	expected := protocol.symbols(mut session, query)!
	mut index := &session.documents.symbols
	assert index.cache.cost > 0
	assert index.cache.oldest != none
	assert index.cache.latest != none
	session.documents.symbols.budget = uint(0)
	session.documents.symbols.evict(0)
	assert index.cache.cost == 0
	assert index.cache.oldest == none
	assert index.cache.latest == none
	assert index.entries.len == 0
	assert protocol.symbols(mut session, query)! == expected
	assert index.cache.cost == 0
	assert index.entries.len == 0
}

fn test_workspace_symbol_eviction_follows_access_and_releases_replaced_rows() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	query := Pattern.folded('')
	expected := protocol.symbols(mut session, query.text)!
	mut index := &session.documents.symbols
	first := index.cache.oldest?.value
	last := index.cache.latest?.value
	index.cached(first.key, query)?
	assert index.cache.latest?.value.key == first.key
	budget := first.cache_cost() + last.cache_cost()
	session.documents.symbols.budget = uint(int(budget))
	session.documents.symbols.evict(0)
	assert index.cache.cost == budget
	assert index.cache.oldest?.value.key == last.key
	assert index.cache.latest?.value.key == first.key
	assert index.entries.len == 2
	renamed := 'replacement'
	growth := renamed.len - last.name(0).len
	session.documents.symbols.budget = uint(int(budget) + growth)
	session.documents.symbols.evict(0)
	os.write_file(fixture.root + '/other/item.v', 'fn ${renamed}() {}')!
	session.refresh_workspace([lsp.FileEvent{last.key, .changed}])!
	assert last.key !in index.entries
	assert protocol.symbols(mut session, renamed)!.len == 1
	replacement := index.entries[last.key] or { panic('missing replacement') }
	replaced := replacement.value
	assert replaced.rows.len == 1
	assert replaced.name(0) == renamed
	assert index.cache.cost == first.cache_cost() + replaced.cache_cost()
	assert index.cache.oldest?.value.key == first.key
	os.rm(fixture.root + '/caller/item.v')!
	session.refresh_workspace([lsp.FileEvent{first.key, .deleted}])!
	assert index.cache.cost == replaced.cache_cost()
	assert index.cache.oldest?.value.key == replaced.key
	assert expected.map(it.name) == ['caller', 'Item', 'work', 'Other']
	current := protocol.symbols(mut session, query.text)!
	assert current.map(it.name) == ['Item', 'work', 'replacement']
	assert index.cache.cost <= index.budget
}

fn test_symbol_prefilter_does_not_publish_rejected_disk_inputs() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	uri := 'file://' + fixture.root + '/other/item.v'
	mut index := &session.documents.symbols
	content := '// wrapper middle version\nfn other() {}'
	os.write_file(fixture.root + '/other/item.v', content)!
	session.refresh_workspace([lsp.FileEvent{uri, .changed}])!
	query := 'WRAPPER'
	assert protocol.symbols(mut session, query)!.len == 0
	assert session.documents.store.id(uri) == none
	session.documents.symbols.budget = uint(0)
	session.documents.symbols.evict(0)
	rejected := 'WRAPPER_VERSION'
	assert protocol.symbols(mut session, rejected)!.len == 0
	assert session.documents.files.len() == 0
	assert session.documents.store.id(uri) == none
	assert uri !in index.entries
}

fn test_symbol_summaries_reuse_all_positions_across_queries() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	content := '// commentOnly\nstruct Present {}\nfn next() { absent() }'
	os.write_file(fixture.root + '/main.v', content)!
	provider := ObservedWorkspace{Workspaces.system()!, &WorkspaceReads{}}
	mut session := Session.new(&Store{}, provider)
	session.state = .running
	session.index_workspace(['file://' + fixture.root])!
	mut index := &session.documents.symbols
	rejected := 'absent'
	assert protocol.symbols(mut session, rejected)!.len == 0
	summary := index.entries[fixture.uri] or { panic('missing summary') }
	assert summary.value.rows.len == 2
	assert summary.value.name(0) == 'Present'
	assert summary.value.name(1) == 'next'
	reads := provider.reads.files.len
	assert protocol.symbols(mut session, rejected)!.len == 0
	assert provider.reads.files.len == reads
	query := 'Present'
	found := protocol.symbols(mut session, query)!
	assert found.len == 1
	assert found[0].name == 'Present'
	assert found[0].location.range.start.line == 1
	complete := index.entries[fixture.uri] or { panic('missing summary') }
	assert voidptr(complete) == voidptr(summary)
	assert provider.reads.files.len == reads
	assert session.documents.store.id(fixture.uri) == none
	assert protocol.symbols(mut session, query)! == found
	assert index.cache.cost <= index.budget
}

fn test_symbol_notifications_invalidate_summaries_without_retaining_inputs() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	provider := ObservedWorkspace{Workspaces.system()!, &WorkspaceReads{}}
	mut session := Session.new(&Store{}, provider)
	session.state = .running
	session.index_workspace(['file://' + fixture.root])!
	query := 'work'
	before := protocol.symbols(mut session, query)!
	mut reads := provider.reads
	reads.files.clear()
	os.write_file(fixture.root + '/main.v', '\nfn work() {}')!
	event := lsp.FileEvent{fixture.uri, .changed}
	session.refresh_workspace([event])!
	after := protocol.symbols(mut session, query)!
	assert after[0].location.range.start.line == 1
	assert before[0].location.range.start.line == 2
	assert reads.files == [fixture.uri, fixture.uri]
	assert session.documents.store.id(fixture.uri) == none
	assert session.documents.files.len() == 0
	session.documents.symbols.budget = uint(0)
	session.documents.symbols.evict(0)
	reads.files.clear()
	os.write_file(fixture.root + '/main.v', '\n\nfn work() {}')!
	session.refresh_workspace([event])!
	assert session.documents.symbols.entries.len == 0
	restored := protocol.symbols(mut session, query)!
	assert restored[0].location.range.start.line == 2
	assert reads.files == [fixture.uri, fixture.uri]
	assert session.documents.symbols.cache.cost == 0
}

fn test_failed_symbol_notification_keeps_published_summaries() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	query := ''
	before := protocol.symbols(mut session, query)!
	bytes := session.documents.symbols.cache.cost
	epoch := session.documents.projects.structure
	os.write_file(fixture.root + '/main.v', 'fn replaced() {}')!
	invalid := [u8(0xff)].bytestr()
	os.write_file(fixture.root + '/other/item.v', invalid)!
	first := lsp.FileEvent{fixture.uri, .created}
	uri := 'file://' + fixture.root + '/other/item.v'
	second := lsp.FileEvent{uri, .changed}
	if _ := session.refresh_workspace([first, second]) {
		assert false
	}
	assert session.documents.projects.structure == epoch
	assert session.documents.symbols.cache.cost == bytes
	assert protocol.symbols(mut session, query)! == before
}

fn test_new_module_input_invalidates_references_without_target_spelling() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	mut session := fixture.session()!
	mut documents := &session.documents
	options := ReferenceOptions{true, documents.encoding}
	query := fixture.query(mut session)!
	assert options.execute(mut documents, query)!.len == 3
	uri := 'file://' + fixture.root + '/caller/shadow.v'
	id := documents.store.open(uri, 1, 'module caller\nconst dep = 1')!
	assert options.execute(mut documents, query)!.len == 2
	assert documents.projects.workspace_contains(id)
	documents.store.close(uri)!
	documents.close_analysis()
	reopened := fixture.query(mut session)!
	assert options.execute(mut documents, reopened)!.len == 3
}

fn test_method_visibility_limits_reference_search_to_eligible_modules() {
	fixture := DemandFixture.new()!
	defer { os.rmdir_all(fixture.root) or { panic(err) } }
	dir := fixture.root + '/dep'
	uri := 'file://' + dir + '/item.v'
	peer := 'file://' + dir + '/peer.v'
	caller := 'file://' + fixture.root + '/caller/item.v'
	declaration := 'module dep\npub struct Item {}\nfn (x Item) hidden() {}'
	os.write_file(dir + '/item.v', declaration)!
	peer_code := 'module dep\nfn peer(x Item) { x.hidden() }'
	os.write_file(dir + '/peer.v', peer_code)!
	external := 'module caller\nimport dep\nfn use(x dep.Item) { x.hidden() }'
	os.write_file(fixture.root + '/caller/item.v', external)!
	provider := ObservedWorkspace{Workspaces.system()!, &WorkspaceReads{}}
	mut session := Session.new(&Store{}, provider)
	session.index_workspace(['file://' + fixture.root])!
	mut documents := &session.documents
	options := ReferenceOptions{true, documents.encoding}
	id := documents.store.open(uri, 1, declaration)!
	view := documents.store.view(id)!
	snapshot := documents.project(view)!
	point := declaration.index('hidden')?
	query := ProjectPosition{snapshot, id, point}
	loads := provider.reads.resolved.len
	private := options.execute(mut documents, query)!
	assert private.map(it.uri) == [uri, peer]
	assert provider.reads.resolved.len == loads
	exported := declaration.replace('fn (x', 'pub fn (x')
	documents.store.change(uri, 2, [Edit{ text: exported }], .utf16)!
	updated := documents.project(documents.store.view(id)!)!
	target := ProjectPosition{updated, id, exported.index('hidden')?}
	public := options.execute(mut documents, target)!
	assert public.map(it.uri) == [caller, uri, peer]
}

fn test_disk_filter_outlives_reused_read_buffer() {
	directory := os.join_path(os.temp_dir(), 'vpls-filter-${os.getpid()}')
	os.mkdir_all(directory)!
	defer { os.rmdir_all(directory) or { panic(err) } }
	path := os.join_path(directory, 'main.v')
	uri := urllib.URL{ scheme: 'file', path: path }.str()
	provider := Workspaces.system()!
	mut buffer := []u8{}
	first := Pattern.folded('needle_value')
	content := 'fn needle_value() {}'
	os.write_file(path, content)!
	before := provider.filter(uri, Control{}, mut buffer)!
	assert buffer.len == content.len + 1
	storage := buffer.data
	os.write_file(path, 'fn output_value() {}')!
	after := provider.filter(uri, Control{}, mut buffer)!
	assert buffer.data == storage
	assert before.may_contain(first.fragments)
	assert !after.may_contain(first.fragments)
}

fn test_disk_filter_streams_growing_files_and_validates_the_last_chunk() {
	directory := os.join_path(os.temp_dir(), 'vpls-stream-${os.getpid()}')
	os.mkdir_all(directory)!
	defer { os.rmdir_all(directory) or { panic(err) } }
	path := os.join_path(directory, 'main.v')
	uri := urllib.URL{ scheme: 'file', path: path }.str()
	provider := Workspaces.system()!
	mut buffer := []u8{}
	name := NameMatch.identifier.fragments('needle_value')
	block := 64 * 1024
	for split in 0 .. 5 {
		prefix := ' '.repeat(block - split)
		os.write_file(path, prefix + '😀needle_value')!
		filter := provider.filter(uri, Control{}, mut buffer)!
		assert filter.may_contain(name)
		assert buffer.len == block
	}
	start := ' '.repeat(2 * block - 3)
	os.write_file(path, start + 'needle_value')!
	first := provider.filter(uri, Control{}, mut buffer)!
	os.write_file(path, start + '\xf0\x9f')!
	if _ := provider.filter(uri, Control{}, mut buffer) {
		assert false
	}
	os.write_file(path, start + 'other')!
	other := provider.filter(uri, Control{}, mut buffer)!
	assert !other.may_contain(name)
	assert first.may_contain(name)
}
