module main

import json2
import modules.lsp { CompletionItem, CompletionList }
import modules.project { Module }
import modules.rpc { Id, Payload, RemoteError, Request }
import modules.testkit.protocol { Client }
import modules.text { Edit, EditBuffer, Encoding, Position }
import modules.vfs { FileId }

const resolve_item = 'completionItem/resolve'

fn completion_at(mut client Client, point Position) !CompletionList {
	params := '{"textDocument":{"uri":"untitled:completion"},' +
		'"position":${json2.encode(point)}}'
	response := client.request('textDocument/completion', params)!
	return (response.outcome as Payload).decode[CompletionList]()
}

fn test_completion_projects_unicode_edits_in_all_encodings() {
	encodings := {
		'utf-8':  Encoding.utf8
		'utf-16': .utf16
		'utf-32': .utf32
	}
	for label, encoding in encodings {
		check_completion_encoding(label, encoding)!
	}
}

fn check_completion_encoding(label string, encoding Encoding) ! {
	mut client := Client.start(label)!
	content := 'fn f(value int) { /* 中😀 */ use(vawrong) }'
	id := client.store.open('untitled:completion', 1, content)!
	view := client.store.view(id)!
	start := content.index('vawrong') or { return error('missing name') }
	point := view.text.position(start + 2, encoding)!
	report := completion_at(mut client, point)!
	assert report.items.len == 1
	assert !report.is_incomplete
	item := report.items[0]
	assert item.label == 'value'
	assert item.kind == ?int(6)
	assert item.sort_text == 'value'
	assert item.filter_text == 'value'
	edit := Edit{item.text_edit.range, item.text_edit.new_text}
	mut buffer := EditBuffer(view.text).apply([edit], encoding)!
	changed := buffer.snapshot()
	assert changed.content == content.replace('vawrong', 'value')
	assert client.store.view(id)!.text.content == content
}

fn test_completion_limits_refreshes_and_retains_old_results() {
	mut client := Client.initialize('{}')!
	mut names := []string{}
	for index in 0 .. 130 { names << 'item${index:03}' }
	parameters := names[1..].map(it + ' int').join(', ')
	content := 'const item000 = 0\nfn f(${parameters}) { use(item) }'
	id := client.store.open('untitled:completion', 1, content)!
	offset := content.last_index('item')? + 4
	snapshot := client.store.view(id)!.text
	point := snapshot.position(offset, .utf16)!
	first := completion_at(mut client, point)!
	assert first.items.len == 128
	assert first.items[0].label == 'item000'
	assert first.items[0].kind == ?int(21)
	assert first.is_incomplete
	renames := ['item000', 'other00', 'item129', 'last129']
	changed := content.replace_each(renames)
	params := '{"textDocument":{"uri":"untitled:completion","version":2},' +
		'"contentChanges":[{"text":${json2.encode(changed)}}]}'
	client.notify('textDocument/didChange', params)!
	latest := completion_at(mut client, point)!
	assert latest.items.map(it.label) == names[1..129]
	assert !latest.is_incomplete
	assert first.items[0].label == 'item000'
	assert client.store.view(id)!.text.content == changed
}

fn test_completion_escapes_keywords_and_omits_unsupported_kind() {
	capabilities := '{"textDocument":{"completion":' +
		'{"completionItemKind":{"valueSet":[]}}}}'
	mut client := Client.initialize(capabilities)!
	content := 'fn f(@type int) { use(@ty) }'
	client.store.open('untitled:completion', 1, content)!
	offset := content.index('@ty)')? + 3
	report := completion_at(mut client, Position{0, offset})!
	assert report.items.len == 1
	item := report.items[0]
	assert item.label == '@type'
	assert item.text_edit.new_text == '@type'
	assert item.kind == none
	assert !json2.encode(item).contains('"kind"')
}

fn test_completion_validates_lifecycle_positions_and_synchronization() {
	mut client := Client.initialize('{}')!
	client.store.open('untitled:completion', 1, 'fn f(value int) { use() }')!
	params := '{"textDocument":{"uri":"untitled:completion"},' +
		'"position":{"line":0,"character":22}}'
	for invalid in ['{}', '[]', params.replace('22', '-1')] {
		result := client.request('textDocument/completion', invalid)!
		assert (result.outcome as RemoteError).code == -32602
	}
	broken := '{"textDocument":{"uri":"untitled:completion","version":2},' +
		'"contentChanges":[{"range":{},"text":"x"}]}'
	client.notify('textDocument/didChange', broken)!
	lost := client.request('textDocument/completion', params)!
	assert (lost.outcome as RemoteError).code == -32801
	close := '{"textDocument":{"uri":"untitled:completion"}}'
	client.notify('textDocument/didClose', close)!
	closed := client.request('textDocument/completion', params)!
	assert (closed.outcome as RemoteError).code == -32602
	client.store.open('untitled:completion', 5,
		'fn f(value int) { use() }')!
	reopened := client.request('textDocument/completion', params)!
	assert reopened.outcome is Payload
	client.session.handle(Request{Id(i32(2)), 'shutdown', none})
	late := client.request('textDocument/completion', params)!
	assert (late.outcome as RemoteError).code == -32600
}

fn test_completion_isolates_dependency_sync_and_checks_unicode_boundaries() {
	mut client := Client.initialize('{}')!
	library := client.store.open('untitled:lib', 1, 'pub struct Row {}')!
	content := 'import lib\nfn f(value lib.Row) { /* 😀 */ use(va) }'
	app := client.store.open('untitled:completion', 1, content)!
	modules := [
		Module[FileId]{'lib', [library]},
		Module[FileId]{'app', [app]},
	]
	client.modules(modules)
	view := client.store.view(app)!
	offset := content.index('va)')? + 2
	point := view.text.position(offset, .utf16)!
	report := completion_at(mut client, point)!
	assert report.items.len == 1
	unicode := view.text.position(content.index('😀')?, .utf16)!
	character := unicode.character + 1
	invalid := '{"textDocument":{"uri":"untitled:completion"},' +
		'"position":{"line":1,"character":${character}}}'
	broken_position := client.request('textDocument/completion', invalid)!
	assert (broken_position.outcome as RemoteError).code == -32602
	broken := '{"textDocument":{"uri":"untitled:lib","version":2},' +
		'"contentChanges":[{"range":{},"text":"x"}]}'
	client.notify('textDocument/didChange', broken)!
	params := '{"textDocument":{"uri":"untitled:completion"},' +
		'"position":${json2.encode(point)}}'
	local := client.request('textDocument/completion', params)!
	assert (local.outcome as Payload).decode[CompletionList]()! == report
	lost := client.request('textDocument/typeDefinition', params)!
	assert (lost.outcome as RemoteError).code == -32801
}

fn test_enum_comparisons_follow_only_the_typed_operand() {
	header := [
		'enum Tone { blue red }',
		'enum Light { green none red }',
		'type Shade = Tone',
		'struct Lamp { light Light }',
		'fn f(t Tone, l Lamp, s Shade, opt ?Tone) {',
	].join('\n') + '\n'
	cases := {
		't in [.|]':                         'blue,red'
		't !in [.red, .b|ad]':               'blue'
		's in [Tone.red, (.|)]':             'blue,red'
		'l.light == .|':                     'green,none,red'
		'.| != l.light':                     'green,none,red'
		'for l.light in [.|] { break }':     'green,none,red'
		't in [check(l.light == .|), .red]': 'green,none,red'
		'l.light in [.no|bad]':              'none'
		'l.light in [.@no|bad]':             '@none'
		'opt in [.|]':                       ''
		'.| in [Tone.red]':                  ''
		'.| == .red':                        ''
		't < .|':                            ''
		't in [[.|]]':                       ''
	}
	check_enum_completions(header, cases, '\n}')!
}

fn test_parallel_values_keep_their_own_enum_context() {
	header := [
		'enum Tone { blue }',
		'enum Light { green }',
		'fn pair() (Tone, Light) { return Tone.blue, Light.green }',
		'fn f(t Tone, l Light) {',
	].join('\n') + '\n'
	cases := {
		'a, b := t, l\n a in [.|]':             'blue'
		'a, _, b := t, 3, l\n b in [.|]':       'green'
		'a, b := unknown(), t\n b in [.|]':     'blue'
		'{ t, l := l, t\n l in [.|] }':         'blue'
		'for x, y, z in [t] { z in [.|] }':     ''
		'mut a, mut b := t, l\n a, b += .|, l': ''
		'mut xs := [t]\n xs[0], _ = .|, 0':     'blue'
		'a, b := pair()\n a in [.|]':           'blue'
		'a, b := pair()\n b in [.|]':           'green'
		'_, b := pair()\n b in [.|]':           'green'
		'a, b, c := pair()\n b in [.|]':        ''
		'a, b := t\n a in [.|]':                ''
		'a, x.y, b := t, t, l\n b in [.|]':     ''
		'a, b := t, l, l\n b in [.|]':          ''
		'mut a, mut b := t, l\n a, b = .|, l':  'blue'
		'mut a, mut b := t, l\n a, b = t, .|':  'green'
		'mut a, mut b := t, l\n a, b = .|':     ''
	}
	check_enum_completions(header, cases, '\n}')!
}

fn test_enum_context_projects_generic_and_wrapped_results() {
	header := [
		'enum Light { green }',
		'struct Box {}',
		'fn (b Box) pair[T](x T) (int, []T) { return 1, [x] }',
		'fn maybe() ?(int, Light) { return 1, .green }',
		'fn read() !(int, Light) { return 1, .green }',
		'fn f(ok bool, b Box, l Light) ! {',
	].join('\n') + '\n'
	cases := {
		'_, xs := b.pair(l)\n xs[0] == .|':                     'green'
		'if _, v := maybe() { v == .| }':                       'green'
		'_, v := read()!\n v == .|':                            'green'
		'_, v := if ok { read()! } else { read()! }\n v == .|': 'green'
		'_, v := maybe()\n v == .|':                            ''
		'x := read()!\n _, v := x\n v == .|':                   ''
	}
	check_enum_completions(header, cases, '\n}')!
}

fn test_return_members_follow_their_signature_slot() {
	header := 'enum Tone { blue }\nenum Light { green }\n'
	cases := {
		'fn f() (Tone, Light) { return .|, .green }':               'blue'
		'fn f() !(Tone, Light) { return .blue, .| }':               'green'
		'fn f() { _ := fn () (Tone, Light) { return .blue, .| } }': 'green'
	}
	check_enum_completions(header, cases, '')!
}

fn test_match_results_follow_each_value_producing_branch() {
	header := [
		'enum Tone { blue }',
		'enum Light { green }',
		'type Event = Changed(Light) | Idle',
		'@[noreturn]\nfn stop() { panic("stop") }',
		'fn idle() {}',
		'fn f(t Tone, l Light, n int, event Event) {',
		'v := match n {',
	].join('\n')
	nested := 'match t { .blue { l } }'
	payload := 'match event { Event.Changed(x) { x } else { l } }'
	cases := {
		'0 { t } else { .blue }':        'blue'
		'0 { t } else { .green }':       ''
		'0 { t } else { stop() }':       'blue'
		'0 { idle() } else { t }':       ''
		'0 { stop() } else { stop() }':  ''
		'0 { .blue } else { t }':        ''
		'0 { Tone.blue } else { t }':    'blue'
		'0 { l } else { return }':       'green'
		'0 { return } else { t }':       'blue'
		'0 { t } else { l }':            ''
		'0 { unresolved() } else { t }': ''
		'0 { l } else { unresolved() }': ''
		'0 { return } else { return }':  ''
		'0 { t := l\n t } else { l }':   'green'
		'0 { t := l\n t } else { t }':   ''
		'0 { ${nested} } else { l }':    'green'
		'0 { ${payload} } else { l }':   'green'
	}
	check_enum_completions(header, cases, '}\n v in [.|]\n}')!
}

fn test_match_branch_completion_in_expected_and_inferred_contexts() {
	header := [
		'enum Tone { blue }',
		'enum Light { green }',
		'fn id[T](x T) T { return x }',
		'fn take(t Tone) Tone { return t }',
		'fn first[T](a T, b T) T { return a }',
		'fn f(n int, t Tone, l Light) Tone {',
	].join('\n') + '\n'
	choice := 'match n { 0 { .| } else { .blue } }'
	outer := 'match n { 0 { ${choice} } else { t } }'
	mixed := 'match n { 0 { t } else { ${choice} } }'
	cases := {
		'return ${choice}':           'blue'
		'return ${outer}':            'blue'
		'return take(${outer})':      'blue'
		'x := id(${mixed})':          'blue'
		'x := first(${outer}, t)':    'blue'
		'mut x := l\n x = ${choice}': 'green'
		'v := ${choice}':             ''
	}
	check_enum_completions(header, cases, '\n}')!
}

fn test_conditional_results_follow_only_value_producing_paths() {
	header := [
		'enum Tone { blue }',
		'enum Light { green }',
		'fn maybe() ?Tone { return .blue }',
		'fn f(ok bool, t Tone, l Light) {',
		'v := ',
	].join('\n')
	nested := 'match l { .green { t } }'
	cases := {
		'if ok { .blue } else { t }':                   'blue'
		'if ok { .green } else { t }':                  ''
		'if ok { .blue } else { t := l\n t }':          ''
		'if ok { t } else { t }':                       'blue'
		'if ok { t } else if ok { return } else { t }': 'blue'
		'if ok { l } else if ok { l } else { t }':      ''
		'if ok { t } else if ok { t }':                 ''
		'if ok { t := l\n t } else { l }':              'green'
		'if ok { t := l\n t } else { t }':              ''
		'if x := maybe() { x } else { t }':             'blue'
		'if x := maybe() { x } else { x }':             ''
		'if ok { ${nested} } else { t }':               'blue'
		'if ok { t }':                                  ''
		'if ok { t } else {}':                          ''
		'if ok { t } else { unknown() }':               ''
		'if ok { return } else { return }':             ''
	}
	check_enum_completions(header, cases, '\n v in [.|]\n}')!
}

fn test_parallel_conditional_results_keep_separate_value_slots() {
	header := [
		'enum Tone { blue }',
		'enum Light { green }',
		'fn maybe(t Tone) ?Tone { return t }',
		'fn f(ok bool, t Tone, l Light) {',
	].join('\n') + '\n'
	tone := 'if ok { t } else { t }'
	light := 'if ok { l } else { l }'
	guard := 'if x := maybe(t) { x } else { t }'
	both := 'a, b := ${tone}, ${light}'
	first := 'a, b := ${guard}, ${light}'
	last := 'a, b := ${light}, ${guard}'
	cases := {
		'${both}\n a in [.|]':  'blue'
		'${both}\n b in [.|]':  'green'
		'${first}\n a in [.|]': 'blue'
		'${first}\n b in [.|]': 'green'
		'${last}\n a in [.|]':  'green'
		'${last}\n b in [.|]':  'blue'
	}
	check_enum_completions(header, cases, '\n}')!
}

fn test_conditional_branches_receive_the_expected_enum_type() {
	header := [
		'enum Tone { blue }',
		'enum Light { green }',
		'fn take(t Tone) Tone { return t }',
		'fn f(ok bool, t Tone, l Light) Tone {',
	].join('\n') + '\n'
	choice := 'if ok { .| } else { .blue }'
	cases := {
		'x := if ok { .| } else { l }':                       'green'
		'x := if ok { .| } else if ok { return } else { t }': 'blue'
		'return ${choice}':                                   'blue'
		'return take(${choice})':                             'blue'
		'return match t { .blue { ${choice} } }':             'blue'
		'mut x := l\n x = ${choice}':                         'green'
		'x := if ok { t } else if ok { .| } else { t }':      'blue'
		'x := if ok { t } else { ${choice} }':                'blue'
		'x := ${choice}':                                     ''
	}
	check_enum_completions(header, cases, '\n}')!
}

fn test_constant_collection_element_types() {
	header := [
		'enum Tone { blue red }',
		'enum Light { green }',
		"const palette = {'one': Tone.blue, 'two': .red}",
		'const layers = [[Tone.red, .blue]]',
		'const fixed = [Tone.red, .blue]!',
		'const broken = [Tone.red, .absent]',
		'const mixed = [Tone.red, Light.green]',
		'const deep = [[Tone.red], Tone.blue]',
		'const foreign = [Missing.red]',
		'const typed = map[string]Tone{}',
		'const wide = [[1]Tone{}, [2]Tone{}]',
		'const n = 1',
		'const m = 2',
		'const symbolic = [[n]Tone{}, [m]Tone{}]',
		'const keys = [map[string]Tone{}, map[int]Tone{}]',
		'const uneven = [[Tone.red]!, [.red, .blue]!]',
		'fn f() {',
	].join('\n') + '\n v := '
	cases := {
		"palette['one']": 'blue,red'
		'layers[0][0]':   'blue,red'
		'broken[0]':      ''
		'mixed[0]':       ''
		'deep[0]':        ''
		'foreign[0]':     ''
		"typed['key']":   'blue,red'
		'fixed[0]':       'blue,red'
		'uneven[0][0]':   ''
		'wide[0][0]':     ''
		"keys[0]['a']":   ''
		'symbolic[0][0]': ''
	}
	check_enum_completions(header, cases, '\n v in [.|]\n}')!
}

fn test_enum_context_in_collection_values() {
	header := [
		'enum Tone { blue red }',
		'fn take(xs [][]Tone) {}',
		'fn f(t Tone) [][]Tone {',
	].join('\n') + '\n'
	choice := 'match 1 { 0 { .| } else { .red } }'
	cases := {
		'xs := [t, .|]':                         'blue,red'
		"xs := {'one': t, 'two': .|}":           'blue,red'
		'xs := [Tone.blue, .red]\n xs[0] == .|': 'blue,red'
		"xs := map[string]Tone{'key': .|}":      'blue,red'
		'xs := []Tone{len: 1, init: .|}':        'blue,red'
		'xs := [..]Tone[.blue, .|]':             'blue,red'
		'xs := [t, ${choice}]':                  'blue,red'
		'xs := [t, .red]!\n xs[0] in [.|]':      'blue,red'
		'xs := [[t], [.|]]':                     'blue,red'
		'xs := [[t]!, [.|]!]':                   'blue,red'
		"xs := [{'one': t}, {'two': .|}]":       'blue,red'
		'xs := [[[t]], [[.|]]]':                 'blue,red'
		'take([[.red, .|]])':                    'blue,red'
		'take([[.red], [.|]])':                  'blue,red'
		'return [[.red], [.|]]':                 'blue,red'
		'xs := [.blue, .|]':                     ''
	}
	check_enum_completions(header, cases, '\n}')!
}

fn test_nested_collection_projections_require_matching_types() {
	header := 'enum Tone { blue red }\nfn f(t Tone) {\n xs := '
	arrays := {
		'[[t], [.red]]':          'blue,red'
		'[[t]!, [.red]!]':        'blue,red'
		'[[t]!, [.red, .blue]!]': ''
		'[[1]Tone{}, [t]!]':      'blue,red'
	}
	maps := {
		"[{'a': t}, {'b': .red}]":       'blue,red'
		"[{'a': t}, {1: .red}]":         ''
		"[map[string]Tone{}, {'a': t}]": 'blue,red'
	}
	check_enum_completions(header, arrays, '\n xs[1][0] == .|\n}')!
	check_enum_completions(header, maps, "\n xs[1]['a'] == .|\n}")!
}

fn test_imported_constant_element_type_follows_edits_and_close() {
	mut client := Client.start('utf-16')!
	api := 'pub enum Tone { blue }\npub enum Light { green }\n'
	tone := api + "pub const colors = {'one': Tone.blue}"
	light := api + "pub const colors = {'one': Light.green}"
	uri := 'untitled:palette'
	lib := client.store.set_disk(uri, tone)!
	content := [
		'import palette',
		'fn f() {',
		" v := palette.colors['one']",
		' v in [.]',
		'}',
	].join('\n')
	file := client.store.open('untitled:completion', 1, content)!
	app := Module[FileId]{'app', [file]}
	palette := Module[FileId]{'palette', [lib]}
	client.modules([app, palette])
	offset := content.index('.]')? + 1
	point := client.store.view(file)!.text.position(offset, .utf16)!
	initial := completion_at(mut client, point)!
	assert initial.items.map(it.label) == ['blue']
	client.store.open(uri, 1, light)!
	edited := completion_at(mut client, point)!
	assert edited.items.map(it.label) == ['green']
	client.store.close(uri)!
	assert completion_at(mut client, point)! == initial
}

fn check_enum_completions(prefix string, cases map[string]string,
	suffix string) ! {
	mut client := Client.initialize('{}')!
	for expression, labels in cases {
		marked := expression + suffix
		cursor := marked.index('|') or { return error(expression) }
		offset := prefix.len + cursor
		source := prefix + marked.replace_once('|', '')
		id := client.store.set_disk('untitled:completion', source)!
		view := client.store.view(id)!
		point := view.text.position(offset, .utf16)!
		items := completion_at(mut client, point)!.items
		names := items.map(it.label)
		assert names.join(',') == labels, expression
		assert items.map(it.text_edit.new_text) == names
		assert items.all(it.kind == ?int(20))
	}
}

fn test_escaped_fields_keep_distinct_selector_and_initializer_edits() {
	mut client := Client.initialize('{}')!
	header := 'struct Row { @type, type int }\nfn f(r Row) { '
	cases := {
		'r.ty|':                     '@type,type'
		'r.@ty|':                    '@type,type'
		'Row{@type: 1, ty|}':        'type: '
		'Row{type: 0, @ty|}':        '@type: '
		'Row{type: 0, @type: 1, |}': ''
	}
	for expression, edits in cases {
		source := header + expression.replace('|', '') + ' }'
		id := client.store.set_disk('untitled:completion', source)!
		offset := header.len + expression.index('|')?
		snapshot := client.store.view(id)!.text
		point := snapshot.position(offset, .utf16)!
		items := completion_at(mut client, point)!.items
		actual := items.map(it.text_edit.new_text)
		assert actual.join(',') == edits, expression
		for item in items {
			start := snapshot.offset(item.text_edit.range.start, .utf16)!
			assert item.filter_text.starts_with(source[start..offset])
		}
	}
}

fn test_enum_completion_follows_the_imported_iterator_revision() {
	mut client := Client.initialize('{}')!
	library := [
		'pub enum Tone { blue }',
		'pub enum Light { green }',
		'pub struct Stream {}',
		'pub fn (s Stream) next() ?Tone { return none }',
	].join('\n')
	uri := 'untitled:palette'
	palette := client.store.set_disk(uri, library)!
	content := 'import palette\nfn f(s palette.Stream) { for t in s {' +
		' if t in [.] { break } } }'
	caller := client.store.open('untitled:completion', 1, content)!
	modules := [
		Module[FileId]{'palette', [palette]},
		Module[FileId]{'main', [caller]},
	]
	client.modules(modules)
	offset := content.index('.]')? + 1
	point := client.store.view(caller)!.text.position(offset, .utf16)!
	first := completion_at(mut client, point)!
	assert first.items.map(it.label) == ['blue']
	client.store.open(uri, 1, library.replace('?Tone', '?Light'))!
	changed := completion_at(mut client, point)!
	assert changed.items.map(it.label) == ['green']
	client.store.close(uri)!
	assert completion_at(mut client, point)! == first
}

fn test_completion_filters_escaped_and_unescaped_prefixes() {
	cases := {
		'ty':  '@type'
		'@ty': '@type'
		'@pa': 'parameter'
	}
	for prefix, expected in cases {
		mut client := Client.initialize('{}')!
		content := 'fn f(@type int, parameter int) { use(${prefix}) }'
		client.store.open('untitled:completion', 1, content)!
		offset := content.index(') }')?
		point := Position{0, offset}
		report := completion_at(mut client, point)!
		assert report.items.len == 1
		assert report.items[0].label == expected
		assert report.items[0].filter_text.starts_with(prefix)
	}
}

fn test_completion_resolves_embedded_field_declarations() {
	item_caps := '{"resolveSupport":{"properties":["detail"]}}'
	caps := '{"textDocument":{"completion":{"completionItem":${item_caps}}}}'
	mut client := Client.initialize(caps)!
	content := 'struct Part {}\nstruct Whole { Part }\nfn f(w Whole) { w.P }'
	id := client.store.open('untitled:completion', 1, content)!
	offset := content.index('P }')? + 1
	point := client.store.view(id)!.text.position(offset, .utf16)!
	items := completion_at(mut client, point)!.items
	assert items.map(it.label) == ['Part']
	item := items[0]
	assert item.kind == ?int(5)
	resolved := client.result[CompletionItem](resolve_item, json2.encode(item))!
	assert resolved.detail? == 'Part'
	assert resolved.text_edit == item.text_edit
}

fn test_type_completion_obeys_generic_parameter_scope() {
	mut client := Client.initialize('{}')!
	source := [
		'import lib as API',
		'fn f[API, Elem](x API.Row, y Elem) {}',
		'fn g(x API.Row) {}',
	].join('\n')
	id := client.store.open('untitled:completion', 1, source)!
	lib := client.store.set_disk('untitled:lib', 'pub struct Row {}')!
	client.modules([Module[FileId]{'lib', [lib]}, Module[FileId]{'app', [id]}])
	snapshot := client.store.view(id)!.text
	expected := {
		'x AP':  'API'
		'y El':  'Elem'
		'API.R': ''
	}
	for site, label in expected {
		point := snapshot.position(source.index(site)? + site.len, .utf16)!
		items := completion_at(mut client, point)!.items
		if label == '' {
			assert items.len == 0
			continue
		}
		assert items.map(it.label) == [label]
		assert items[0].kind? == 25
	}
	at := source.last_index('API.R')? + 'API.R'.len
	point := snapshot.position(at, .utf16)!
	items := completion_at(mut client, point)!.items
	assert items.map(it.label) == ['Row']
}

fn test_member_completion_uses_receiver_visibility_and_replaces_full_name() {
	mut client := Client.initialize('{}')!
	library := 'pub struct Entry { hidden int\npub: field int }\n' +
		'pub fn (e Entry) find() int { return e.field }'
	content := 'import lib\nfn f(value lib.Entry, rows []lib.Entry) {\n' +
		'value.\n}\nfn other(value lib.Entry) { value.fiWrong }'
	id := client.store.open('untitled:completion', 1, content)!
	lib := client.store.set_disk('untitled:lib', library)!
	client.modules([Module[FileId]{'lib', [lib]}, Module[FileId]{'app', [id]}])
	snapshot := client.store.view(id)!.text
	for site in ['value.', 'value.fi'] {
		start := content.index(site)? + 'value.'.len
		offset := content.index(site)? + site.len
		point := snapshot.position(offset, .utf16)!
		report := completion_at(mut client, point)!
		assert report.items.map(it.label) == ['field', 'find']
		assert report.items[0].kind == ?int(5)
		assert report.items[1].kind == ?int(2)
		edit := report.items[0].text_edit
		assert edit.range.start == snapshot.position(start, .utf16)!
		end := if start == offset { start } else { start + 'fiWrong'.len }
		assert edit.range.end == snapshot.position(end, .utf16)!
	}
}

fn test_edits_keep_member_identity_across_recovery_and_inference() {
	library := 'pub struct Item { pub: field int }\n' +
		'pub struct Row { Item }\npub type Alias = Row\n' +
		'pub interface Reader { read() Item }\n' +
		'pub fn (r Row) read() Item { return r.Item }'
	header := 'import lib as api\nfn marker() {}\n' +
		'fn f(row api.Alias, rows []api.Row) {\n'
	cases := {
		'ap|':                                      'api'
		'row./* gap */ |':                          'field'
		'api. |\nnext := row':                      'Alias'
		'unknown. |':                               ''
		'_ = api.Item{ field: |}':                  'row'
		'marker := 1\nmarker := 2\n_ = mar|':       ''
		'row.|\nnext := row':                       'field'
		'row.|.str()':                              'field'
		'row.\n  fi|eld':                           'field'
		'row./* gap */fi|eld':                      'field'
		'for value in rows { value.fi| }':          'field'
		"m := {'x': row}\nm['x'].fi|":              'field'
		'v := api.Reader(row)\nv.re|':              'read'
		'field := row\n_ = api.Item{ fi| }':        'field'
		'_ = api.Al|':                              'Alias'
		'mut cb := api.Row.read\ncb = api.Row.re|': 'read'
		'api := row\napi.fi|':                      'field'
		'// row.|':                                 ''
		'row.fi|eld':                               'field'
	}
	mut client := Client.start('utf-16')!
	uri := 'untitled:completion'
	app := client.store.open(uri, 1, header + '}')!
	lib := client.store.set_disk('untitled:lib', library)!
	client.modules([Module[FileId]{'lib', [lib]}, Module[FileId]{'app', [app]}])
	roles := {
		'api':   9
		'field': 5
		'read':  2
		'Alias': 7
		'row':   6
	}
	mut version := 1
	for marked, name in cases {
		content := header + marked.replace('|', '') + '\n}'
		version++
		params := '{"textDocument":{"uri":"${uri}","version":${version}},' +
			'"contentChanges":[{"text":${json2.encode(content)}}]}'
		client.notify('textDocument/didChange', params)!
		snapshot := client.store.view(app)!.text
		offset := header.len + marked.index('|')?
		point := snapshot.position(offset, .utf16)!
		items := completion_at(mut client, point)!.items
		if name == '' {
			assert items.len == 0, marked
			continue
		}
		found := items.filter(it.label == name)
		assert found.len == 1, marked
		assert found[0].kind == ?int(roles[name]), marked
		assert snapshot.content == content
	}
}

fn test_callable_completion_inserts_tab_stops_and_resolves_current_docs() {
	options := '{"snippetSupport":true,"documentationFormat":["markdown"],' +
		'"resolveSupport":{"properties":["detail","documentation"]}}'
	caps := '{"textDocument":{"completion":{"completionItem":${options}}}}'
	mut client := Client.initialize(caps)!
	header := 'pub fn fill(mut value []int, left, right int)'
	library := [
		'// Fill the range.',
		header + ' {}',
		'pub fn finish() {}',
		'pub const fixed = 1',
	].join('\n')
	lib := client.store.open('untitled:lib', 1, library)!
	content := 'import lib { /* 😀 */ fiWrong, finish }\n' +
		'fn main() { lib.fi\nlib.fi /* keep */ () }'
	app := client.store.open('untitled:completion', 1, content)!
	client.modules([Module[FileId]{'lib', [lib]}, Module[FileId]{'app', [app]}])
	view := client.store.view(app)!
	start := content.index('fiWrong')?
	at := view.text.position(start + 2, .utf16)!
	selected := completion_at(mut client, at)!
	assert selected.items.map(it.label) == ['fill']
	imported := selected.items[0]
	assert imported.text_edit.new_text == 'fill'
	replaced := view.text.range(start, start + 'fiWrong'.len, .utf16)!
	assert imported.text_edit.range == replaced
	assert imported.insert_text_format == none
	first := content.index('lib.fi')? + 6
	point := view.text.position(first, .utf16)!
	list := completion_at(mut client, point)!
	assert list.items.map(it.label) == ['fill', 'finish', 'fixed']
	item := list.items[0]
	assert item.insert_text_format? == 2
	assert item.text_edit.new_text == r'fill(mut ${1:value}, ${2:left}, ${3:right})$0'
	assert list.items[1].text_edit.new_text == r'finish()$0'
	assert item.detail == none
	assert item.documentation == none
	assert imported.data == item.data
	params := json2.encode(imported)
	client.store.set_disk('untitled:lib', 'pub fn disk_only() {}')!
	resolved := client.result[CompletionItem](resolve_item, params)!
	assert resolved.detail? == header
	assert resolved.documentation?.kind == .markdown
	assert resolved.documentation?.value == 'Fill the range.'
	assert resolved.text_edit == imported.text_edit
	last := content.last_index('lib.fi')? + 6
	existing := view.text.position(last, .utf16)!
	call := completion_at(mut client, existing)!
	assert call.items[0].text_edit.new_text == 'fill'
	client.store.close('untitled:lib')!
	stale := client.request(resolve_item, params)!
	assert (stale.outcome as RemoteError).code == -32801
}
