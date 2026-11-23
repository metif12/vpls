module server

import modules.testkit.protocol { DocumentMethod }
import modules.project { Module }
import modules.lsp { LocationLink }
import modules.rpc { Codec, Payload, RemoteError, Response }
import modules.text { Encoding, Position }
import modules.vfs { FileId, Store, View }

const definition_request = DocumentMethod{ name: 'definition', id: '中😀' }

fn test_definition_projects_cross_file_ranges_in_all_encodings() {
	mut store := &Store{}
	lib_content := '/* 中😀 */ pub struct Item {}'
	app_content := '/* 中😀 */ import lib as api\nfn f() api.Item {}'
	lib := store.set_disk('file:///lib%20types.v', lib_content)!
	app := store.open('untitled:app', 1, app_content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	session.definition_links = true
	inputs := [Module[FileId]{'lib', [lib]}, Module[FileId]{'app', [app]}]
	session_workspace.groups = [inputs]
	session.documents.projects.structure++
	session.index_workspace([])!
	analyzed := session.analysis('untitled:app')!
	view := store.view(app)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		offset := app_content.index('Item')?
		point := view.text.position(offset, encoding)!
		response := definition_request.at(mut session, view.uri, point)
		payload := response.outcome as Payload
		links := payload.decode[[]LocationLink]()!
		assert links.len == 1
		assert links[0].target_uri == 'file:///lib%20types.v'
		assert links[0].origin_selection_range.start == point
		lib_text := store.view(lib)!.text
		start := lib_text.position(lib_content.index('Item')?, encoding)!
		assert links[0].target_selection_range.start == start
		end := lib_text.position(lib_content.len, encoding)!
		assert links[0].target_range.end == end
	}
	current := session.analysis(view.uri)!
	assert voidptr(current.syntax) == voidptr(analyzed.syntax)
	snapshot := session.documents.project(view)!
	assert voidptr(session.documents.project(view)!) == voidptr(snapshot)
	session.definition_links = false
	point := view.text.position(app_content.index('Item')?, .utf32)!
	response := definition_request.at(mut session, view.uri, point)
	locations := (response.outcome as Payload).decode[[]lsp.Location]()!
	assert locations.len == 1
	assert locations[0].uri == 'file:///lib%20types.v'
	assert locations[0].range.start.line == 0
}

fn test_definition_rebuilds_visibility_and_retains_old_project_results() {
	mut store := &Store{}
	lib := store.set_disk('file:///lib.v', 'pub struct Item {}')!
	content := 'import lib\nfn f() lib.Item {}'
	app := store.open('untitled:app', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	session.definition_links = true
	inputs := [Module[FileId]{'app', [app]}, Module[FileId]{'lib', [lib]}]
	session_workspace.groups = [inputs]
	session.documents.projects.structure++
	session.index_workspace([])!
	view := store.view(app)!
	before := session.documents.project(view)!
	offset := content.index('Item')?
	link := before.definition(app, offset)?
	store.open('file:///lib.v', 1, 'struct Item {}')!
	point := view.text.position(offset, .utf16)!
	hidden := definition_request.at(mut session, view.uri, point)
	assert (hidden.outcome as Payload).to_json() == 'null'
	after := session.documents.project(store.view(app)!)!
	assert voidptr(after.source(app)?.view.text) ==
		voidptr(before.source(app)?.view.text)
	assert before.definition(app, offset)? == link
	store.close('file:///lib.v')!
	shown := definition_request.at(mut session, view.uri, point)
	assert (shown.outcome as Payload).decode[[]LocationLink]()!.len == 1
	store.remove_disk('file:///lib.v')
	removed := definition_request.at(mut session, view.uri, point)
	assert (removed.outcome as RemoteError).code == -32801
	absent := [Module[FileId]{'app', [app]}, Module[FileId]{'lib', []}]
	session_workspace.groups = [absent]
	session.documents.projects.structure++
	session.index_workspace([])!
	missing := definition_request.at(mut session, view.uri, point)
	assert (missing.outcome as Payload).to_json() == 'null'
	store.set_disk('file:///lib.v', 'pub struct Item {}')!
	session_workspace.groups = [inputs]
	session.documents.projects.structure++
	session.index_workspace([])!
	definition_request.at(mut session, view.uri, point)
	reloaded := session.documents.project(store.view(app)!)!
	current_link := reloaded.definition(app, offset)?
	assert current_link.target.symbol != link.target.symbol
	assert before.definition(app, offset)? == link
}

fn test_definition_refuses_unsynchronized_dependencies_even_in_cached_world() {
	mut store := &Store{}
	lib := store.open('untitled:lib', 1, 'pub struct Item {}')!
	content := 'import lib\nfn f() lib.Item {}'
	app := store.open('untitled:app', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	inputs := [Module[FileId]{'lib', [lib]}, Module[FileId]{'app', [app]}]
	session_workspace.groups = [inputs]
	session.documents.projects.structure++
	session.index_workspace([])!
	view := store.view(app)!
	point := view.text.position(content.index('Item')?, .utf16)!
	definition_request.at(mut session, view.uri, point)
	bad := '{"jsonrpc":"2.0","method":"textDocument/didChange",' +
		'"params":{"textDocument":{"uri":"untitled:lib","version":2},' +
		'"contentChanges":[{"range":{"start":{"line":0,"character":4},' +
		'"end":{"line":0,"character":0}},"text":"bad"}]}}'
	session.handle(Codec{}.decode(bad)!)
	failed := definition_request.at(mut session, view.uri, point)
	assert (failed.outcome as RemoteError).code == -32801
	mut other_workspace := &protocol.Workspace{ store: store }
	mut other := Session.new(store, other_workspace)
	other.state = .running
	independent := Module[FileId]{'app', [app]}
	other_workspace.groups = [[independent]]
	other.documents.projects.structure++
	other.index_workspace([])!
	assert definition_request.at(mut other, view.uri, point).outcome is Payload
	repair := '{"jsonrpc":"2.0","method":"textDocument/didChange",' +
		'"params":{"textDocument":{"uri":"untitled:lib","version":3},' +
		'"contentChanges":[{"text":"pub struct Item {}"}]}}'
	session.handle(Codec{}.decode(repair)!)
	response := definition_request.at(mut session, view.uri, point)
	assert response.outcome is Payload
}

fn test_definition_returns_null_for_non_names_and_uncertain_bindings() {
	mut store := &Store{}
	content := 'struct Item {}\nstruct Item {}\n' +
		'fn f[T](x T, a int, b Missing, c Item, d C.FILE) {}'
	id := store.open('untitled:x', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	view := store.view(id)!
	for word in ['struct', '[T]', 'int', 'Missing', 'c Item', 'FILE'] {
		base := content.index(word)?
		offset := if word == 'c Item' { base + 2 } else { base }
		point := view.text.position(offset, .utf16)!
		response := definition_request.at(mut session, view.uri, point)
		assert (response.outcome as Payload).to_json() == 'null'
	}
	offset := content.index('x T')? + 2
	point := view.text.position(offset, .utf16)!
	response := definition_request.at(mut session, view.uri, point)
	locations := (response.outcome as Payload).decode[[]lsp.Location]()!
	assert locations.len == 1
	target := view.text.position(content.index('[T]')? + 1, .utf16)!
	assert locations[0].range.start == target
}

fn test_definition_validates_protocol_positions_and_lifecycle() {
	mut store := &Store{}
	store.open('untitled:x', 1, '/* 😀 */ fn f() int {}')!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	point := Position{0, 0}
	early := definition_request.at(mut session, 'untitled:x', point)
	assert (early.outcome as RemoteError).code == -32002
	session.state = .running
	for position in [Position{-1, 0}, Position{0, -1}, Position{0, 4}] {
		response := definition_request.at(mut session, 'untitled:x', position)
		assert (response.outcome as RemoteError).code == -32602
	}
	beyond := definition_request.at(mut session, 'untitled:x', Position{99, 99})
	assert (beyond.outcome as Payload).to_json() == 'null'
	unknown := definition_request.at(mut session, 'untitled:unknown', point)
	assert (unknown.outcome as RemoteError).code == -32602
	positions := [
		'null',
		'{}',
		'{"line":0.5,"character":0}',
		'{"line":0,"character":2147483648}',
	]
	for position in positions {
		packet := '{"jsonrpc":"2.0","id":1,"method":' +
			'"textDocument/definition","params":{"textDocument":' +
			'{"uri":"untitled:x"},"position":${position}}}'
		response := session.handle(Codec{}.decode(packet)!) as Response
		assert (response.outcome as RemoteError).code == -32602
	}
	session.state = .shutdown
	late := definition_request.at(mut session, 'untitled:x', point)
	assert (late.outcome as RemoteError).code == -32600
}

fn test_definition_close_drops_cached_project_without_reusing_ids() {
	mut store := &Store{}
	content := 'struct Item {}\nfn f() Item {}'
	id := store.open('untitled:x', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	view := store.view(id)!
	old := session.documents.project(view)!
	offset := content.last_index('Item')?
	before := old.definition(id, offset)?
	closed := '{"jsonrpc":"2.0","method":"textDocument/didClose",' +
		'"params":{"textDocument":{"uri":"untitled:x"}}}'
	session.handle(Codec{}.decode(closed)!)
	assert session.documents.projects.cached(FileId(0)) == none
	reopened := store.open(view.uri, 2, content)!
	assert reopened != id
	current := session.documents.project(store.view(reopened)!)!
	current_link := current.definition(reopened, offset)?
	assert current_link.target.symbol != before.target.symbol
	assert old.definition(id, offset)? == before
}

fn test_definition_preserves_iterative_deep_type_navigation() {
	mut store := &Store{}
	content := 'fn f[T](x ' + '[]'.repeat(10000) + 'T) {}'
	id := store.open('untitled:deep', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	point := store.view(id)!.text.position(content.last_index('T')?, .utf16)!
	response := definition_request.at(mut session, 'untitled:deep', point)
	locations := (response.outcome as Payload).decode[[]lsp.Location]()!
	assert locations.len == 1
	assert locations[0].range.start == Position{0, 5}
}

fn test_standalone_documents_do_not_share_implicit_module_membership() {
	mut store := &Store{}
	store.open('untitled:library', 1, 'struct Item {}')!
	content := 'fn f() Item {}'
	id := store.open('untitled:app', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	view := store.view(id)!
	point := view.text.position(content.index('Item')?, .utf16)!
	response := definition_request.at(mut session, view.uri, point)
	assert (response.outcome as Payload).to_json() == 'null'
	empty_module := Module[FileId]{'empty', []}
	session_workspace.groups = [[empty_module]]
	session.documents.projects.structure++
	session.index_workspace([])!
	empty := definition_request.at(mut session, view.uri, point)
	assert (empty.outcome as Payload).to_json() == 'null'
}

fn test_unavailable_member_cannot_make_an_ambiguous_type_look_unique() {
	mut store := &Store{}
	first := store.set_disk('file:///one.v', 'struct Item {}')!
	second := store.set_disk('file:///two.v', 'struct Item {}')!
	content := 'fn f() Item {}'
	app := store.open('untitled:app', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	members := Module[FileId]{'app', [first, second, app]}
	session_workspace.groups = [[members]]
	session.documents.projects.structure++
	session.index_workspace([])!
	view := store.view(app)!
	point := view.text.position(content.index('Item')?, .utf16)!
	ambiguous := definition_request.at(mut session, view.uri, point)
	assert (ambiguous.outcome as Payload).to_json() == 'null'
	store.remove_disk('file:///two.v')
	unavailable := definition_request.at(mut session, view.uri, point)
	assert (unavailable.outcome as RemoteError).code == -32801
	remaining := Module[FileId]{'app', [first, app]}
	session_workspace.groups = [[remaining]]
	session.documents.projects.structure++
	session.index_workspace([])!
	resolved := definition_request.at(mut session, view.uri, point)
	locations := (resolved.outcome as Payload).decode[[]lsp.Location]()!
	assert locations[0].uri == 'file:///one.v'
}

fn test_definition_reports_local_names_in_both_lsp_location_forms() {
	mut store := &Store{}
	content := '/* 中😀 */ fn f(x int) { y := x\nuse(y) }'
	id := store.open('untitled:local', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	view := store.view(id)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		session.definition_links = true
		point := view.text.position(content.index('use(y)')? + 4, encoding)!
		target := view.text.position(content.index('y :=')?, encoding)!
		response := definition_request.at(mut session, view.uri, point)
		links := (response.outcome as Payload).decode[[]LocationLink]()!
		assert links.len == 1
		assert links[0].origin_selection_range.start == point
		assert links[0].target_uri == view.uri
		assert links[0].target_selection_range.start == target
		session.definition_links = false
		plain := definition_request.at(mut session, view.uri, point)
		locations := (plain.outcome as Payload).decode[[]lsp.Location]()!
		assert locations.len == 1
		assert locations[0].range.start == target
	}
}

fn test_definition_capture_targets_use_snapshot_protocol_coordinates() {
	mut store := &Store{}
	content := '/* 中😀 */ fn f(seed int, err int) {\n' +
		'if value := get(seed) { call(fn [value] () { use(value) }) }\n' +
		'else { use(err) } }'
	id := store.open('untitled:binding-regions', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	session.definition_links = true
	view := store.view(id)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		point := view.text.position(content.index('use(value)')? + 4, encoding)!
		target := view.text.position(content.index('value :=')?, encoding)!
		response := definition_request.at(mut session, view.uri, point)
		links := (response.outcome as Payload).decode[[]LocationLink]()!
		assert links.len == 1
		assert links[0].target_selection_range.start == target
		assert links[0].origin_selection_range.start == point
		assert links[0].target_uri == view.uri
	}
	point := view.text.position(content.index('use(err)')? + 4, .utf32)!
	response := definition_request.at(mut session, view.uri, point)
	assert (response.outcome as Payload).to_json() == 'null'
}

fn test_body_module_and_closure_type_links_use_negotiated_coordinates() {
	mut store := &Store{}
	library := '/* 中😀 */ pub fn make() {}\npub struct Item {}'
	lib := store.set_disk('file:///body-lib.v', library)!
	content := '/* 中😀 */ import lib as api\nfn f() { api.make()\n' +
		'cb := fn (p api.Item) api.Item { return p } }'
	app := store.open('untitled:body-names', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	session.definition_links = true
	inputs := [Module[FileId]{'lib', [lib]}, Module[FileId]{'app', [app]}]
	session_workspace.groups = [inputs]
	session.documents.projects.structure++
	session.index_workspace([])!
	view := store.view(app)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		session.check_body_links(view, store.view(lib)!)!
	}
}

fn (mut s Session) check_body_links(view View, target View) ! {
	for word in ['make', 'Item'] {
		offset := view.text.content.index(word) or { panic(word) }
		point := view.text.position(offset, s.documents.encoding)!
		response := definition_request.at(mut s, view.uri, point)
		links := (response.outcome as Payload).decode[[]LocationLink]()!
		assert links.len == 1
		assert links[0].target_uri == target.uri
		assert links[0].origin_selection_range.start == point
		start := target.text.content.index(word) or { panic(word) }
		expected := target.text.position(start, s.documents.encoding)!
		assert links[0].target_selection_range.start == expected
	}
}

fn test_initializer_generic_and_implicit_array_links_use_lsp_coordinates() {
	mut store := &Store{}
	content := '// 中😀\nstruct Box[T] { value T = make[T]() }\n' +
		'const cb = fn (index int) { xs := []int{len: index, init: index} }'
	id := store.open('untitled:initializer', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	session.definition_links = true
	view := store.view(id)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		session.check_initializer_links(view)!
	}
}

fn (mut s Session) check_initializer_links(view View) ! {
	content := view.text.content
	expected := {
		'T]()':        content.index('[T]') or { panic('T') } + 1
		'index, init': content.index('index int') or { panic('index') }
		'index}':      -1
	}
	for query, target in expected {
		offset := content.index(query) or { panic(query) }
		point := view.text.position(offset, s.documents.encoding)!
		response := definition_request.at(mut s, view.uri, point)
		payload := response.outcome as Payload
		if target < 0 {
			assert payload.to_json() == 'null'
			continue
		}
		links := payload.decode[[]LocationLink]()!
		assert links.len == 1
		start := view.text.position(target, s.documents.encoding)!
		assert links[0].origin_selection_range.start == point
		assert links[0].target_selection_range.start == start
	}
}

fn test_concurrent_host_references_keep_lsp_ranges_and_metadata_boundaries() {
	mut store := &Store{}
	content := '// 中😀\nfn f(ch chan int, state int) { select {\n' +
		'value := <-ch { lock state { asm amd64 {\n' +
		'mov value, state\n; =r (value)\n; r (state)\n} } }\nelse {} } }'
	id := store.open('untitled:concurrent-host', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	session.definition_links = true
	view := store.view(id)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		session.check_concurrent_links(view)!
	}
}

fn (mut s Session) check_concurrent_links(view View) ! {
	content := view.text.content
	expected := {
		'value)':       content.index('value :=') or { panic('value') }
		'state)':       content.index('state int') or { panic('state') }
		'value, state': -1
	}
	for query, target in expected {
		offset := content.index(query) or { panic(query) }
		point := view.text.position(offset, s.documents.encoding)!
		response := definition_request.at(mut s, view.uri, point)
		payload := response.outcome as Payload
		if target < 0 {
			assert payload.to_json() == 'null'
			continue
		}
		links := payload.decode[[]LocationLink]()!
		assert links.len == 1
		start := view.text.position(target, s.documents.encoding)!
		assert links[0].origin_selection_range.start == point
		assert links[0].target_selection_range.start == start
	}
}

fn test_language_regions_produce_lsp_links_only_for_supported_names() {
	mut store := &Store{}
	content := '// 中😀\nconst base = 1\n' +
		'enum Row { first = base\nsecond = first }\n' +
		'fn f[T](db int) { $for field in T.fields {\n' +
		'sql db { insert field into Row\nselect field from Row } } }'
	id := store.open('untitled:language-host', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	session.definition_links = true
	view := store.view(id)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		session.check_language_links(view)!
	}
}

fn (mut s Session) check_language_links(view View) ! {
	content := view.text.content
	expected := {
		'base\n':     content.index('base =') or { panic('base') }
		'first }':    -1
		'field into': content.index('field in T') or { panic('field') }
		'field from': -1
		'Row\n':      content.index('Row {') or { panic('Row') }
	}
	for query, target in expected {
		offset := content.index(query) or { panic(query) }
		point := view.text.position(offset, s.documents.encoding)!
		response := definition_request.at(mut s, view.uri, point)
		payload := response.outcome as Payload
		if target < 0 {
			assert payload.to_json() == 'null'
			continue
		}
		links := payload.decode[[]LocationLink]()!
		assert links.len == 1
		start := view.text.position(target, s.documents.encoding)!
		assert links[0].origin_selection_range.start == point
		assert links[0].target_selection_range.start == start
	}
}

fn test_member_links_keep_source_and_target_coordinates() {
	mut store := &Store{}
	content := '// 中😀\nenum Color { red }\nstruct Record { value int }\n' +
		'struct Box { child Record }\nfn make() Box { return Box{} }\n' +
		'fn f(input Record) { Color.red\nRecord{value: 1}\n' +
		'__offsetof(Record, value)\ninput.value\n' +
		'item := Record{}\nitem.value\ncb := fn [item] () { item.value }\n' +
		'copy := (input)\ncopy.value\nref := &(Record{})\nref.value\n' +
		'(make()).child.value\nlast() }' +
		'\nfn shapes(pointer &Record, rows []Record, fixed [2]Record, ' +
		'mapped map[string]Record, optional ?Record) {\n' +
		'/*中😀*/ (*pointer).value\nrows[0].value\nfixed[0].value\n' +
		"mapped['key'].value\noptional?.value\nfinish() }\n" +
		'fn fetch() !Record {}\nfn consume() { fetch()!.value\n}'
	id := store.open('untitled:member-links', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	session.definition_links = true
	view := store.view(id)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		session.check_member_links(view)!
	}
}

fn (mut s Session) check_member_links(view View) ! {
	content := view.text.content
	expected := {
		'red\n':           content.index('red }') or { panic('red') }
		'value:':          content.index('value int') or { panic('value') }
		'value)':          content.index('value int') or { panic('value') }
		'value\nitem':     content.index('value int') or { panic('value') }
		'value\ncb':       content.index('value int') or { panic('value') }
		'value }':         content.index('value int') or { panic('value') }
		'value\nref':      content.index('value int') or { panic('value') }
		'value\n(make':    content.index('value int') or { panic('value') }
		'value\nrows':     content.index('value int') or { panic('value') }
		'value\nfixed':    content.index('value int') or { panic('value') }
		'value\nmapped':   content.index('value int') or { panic('value') }
		'value\noptional': content.index('value int') or { panic('value') }
		'value\nfinish':   content.index('value int') or { panic('value') }
		'value\n}':        content.index('value int') or { panic('value') }
		'value\nlast':     content.index('value int') or { panic('value') }
	}
	for query, target in expected {
		offset := content.index(query) or { panic(query) }
		point := view.text.position(offset, s.documents.encoding)!
		response := definition_request.at(mut s, view.uri, point)
		payload := response.outcome as Payload
		links := payload.decode[[]LocationLink]()!
		assert links.len == 1
		start := view.text.position(target, s.documents.encoding)!
		assert links[0].origin_selection_range.start == point
		assert links[0].target_selection_range.start == start
	}
}

fn test_method_and_interface_links_use_precise_names_in_all_encodings() {
	mut store := &Store{}
	content := 'struct Row { number int }\nstruct Store {}\n' +
		'interface Reader { item Row\nread() Row }\n' +
		'fn (s Store) inspect() Row {}\nfn Store.make() Store {}\n' +
		'fn f(store Store, reader Reader) {\n' +
		'/*中😀*/ Store.make().inspect().number\n' +
		'reader.read().number\nreader.item.number\n' +
		'cb := store.inspect\ncb().number\n}'
	id := store.open('untitled:method-links', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	session.definition_links = true
	view := store.view(id)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		session.check_method_links(view)!
	}
}

fn (mut s Session) check_method_links(view View) ! {
	content := view.text.content
	queries := {
		'Store.make() Store': 'Store {}'
		'make().':            'make() Store'
		'inspect().':         'inspect() Row'
		'read().':            'read() Row'
		'item.number':        'item Row'
		'number\n}':          'number int'
	}
	for query, declaration in queries {
		offset := content.index(query) or { panic(query) }
		target := content.index(declaration) or { panic(declaration) }
		point := view.text.position(offset, s.documents.encoding)!
		response := definition_request.at(mut s, view.uri, point)
		payload := response.outcome as Payload
		links := payload.decode[[]LocationLink]()!
		assert links.len == 1
		start := view.text.position(target, s.documents.encoding)!
		assert links[0].origin_selection_range.start == point
		assert links[0].target_selection_range.start == start
	}
}

fn test_alias_links_preserve_names_across_all_encodings() {
	mut store := &Store{}
	content := 'struct Row { number int }\ntype Alias = Row\n' +
		'fn (a Alias) read() Alias {}\nfn Alias.make() Alias {}\n' +
		'fn f() { /*中😀*/ Alias.make().read().number }'
	id := store.open('untitled:alias-links', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	session.definition_links = true
	view := store.view(id)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		session.check_alias_links(view)!
	}
}

fn (mut s Session) check_alias_links(view View) ! {
	content := view.text.content
	queries := {
		'Alias.make() Alias': 'Alias ='
		'Alias.make().':      'Alias ='
		'make().':            'make() Alias'
		'read().':            'read() Alias'
		'number }':           'number int'
	}
	for query, declaration in queries {
		offset := content.index(query) or { panic(query) }
		target := content.index(declaration) or { panic(declaration) }
		point := view.text.position(offset, s.documents.encoding)!
		response := definition_request.at(mut s, view.uri, point)
		payload := response.outcome as Payload
		links := payload.decode[[]LocationLink]()!
		assert links.len == 1
		start := view.text.position(target, s.documents.encoding)!
		assert links[0].origin_selection_range.start == point
		assert links[0].target_selection_range.start == start
	}
}

fn test_embedding_links_preserve_names_across_all_encodings() {
	mut store := &Store{}
	content := 'struct Row { number int }\nstruct Outer { &Row }\n' +
		'fn (x Row) read() Row {}\n' +
		'fn f(x Outer) { /*中😀*/ x.Row.read().number\nx.number }'
	id := store.open('untitled:embedding-links', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	session.definition_links = true
	view := store.view(id)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		session.check_embedding_links(view)!
	}
}

fn (mut s Session) check_embedding_links(view View) ! {
	content := view.text.content
	queries := {
		'Row }':     'Row {'
		'Row.read':  'Row }'
		'read().':   'read() Row'
		'number\nx': 'number int'
		'number }':  'number int'
	}
	for query, declaration in queries {
		offset := content.index(query) or { panic(query) }
		target := content.index(declaration) or { panic(declaration) }
		point := view.text.position(offset, s.documents.encoding)!
		response := definition_request.at(mut s, view.uri, point)
		payload := response.outcome as Payload
		links := payload.decode[[]LocationLink]()!
		assert links.len == 1
		start := view.text.position(target, s.documents.encoding)!
		assert links[0].origin_selection_range.start == point
		assert links[0].target_selection_range.start == start
	}
}
