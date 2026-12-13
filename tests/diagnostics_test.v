module main

import modules.testkit.io { Memory }
import modules.project { BuildConfig, Discovery }
import modules.server { Silent }
import json2
import modules.lsp { DiagnosticReport }
import modules.rpc { Notification, Payload, RemoteError, Request }
import modules.testkit.protocol { Client }
import modules.text { Position }
import modules.vfs { FileId }

fn test_diagnostic_edit_cycle_and_unchanged_wire_shape() {
	mut client := Client.start('utf-16')!
	assert client.open('untitled:x', 1, 'fn f() {')! is Silent
	params := '{"textDocument":{"uri":"untitled:x"}}'
	report := client.result[DiagnosticReport](protocol.pull_method, params)!
	assert report.kind == .full
	items := report.items?
	assert items.len == 1
	issue := items[0]
	assert issue.code == 'parser.expected_token'
	assert issue.message == "expected '}'"
	assert issue.range.start == Position{0, 8}
	assert issue.range.end == Position{0, 8}
	previous := '{"textDocument":{"uri":"untitled:x"},' +
		'"identifier":"vpls","previousResultId":' +
		'${json2.encode(report.result_id)}}'
	second := client.request(protocol.pull_method, previous)!
	unchanged := second.outcome as Payload
	wire := unchanged.decode[map[string]json2.Any]()!
	assert wire['kind']! as string == 'unchanged'
	assert 'items' !in wire
	change := '{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[{"range":{"start":{"line":0,"character":8},' +
		'"end":{"line":0,"character":8}},"text":"}"}]}'
	assert client.notify('textDocument/didChange', change)! is Silent
	cleared := client.result[DiagnosticReport](protocol.pull_method, previous)!
	assert cleared.kind == .full
	assert cleared.items?.len == 0
	assert cleared.result_id != report.result_id
}

fn test_diagnostics_reject_lost_synchronization_and_recover() {
	mut client := Client.start('utf-16')!
	client.open('untitled:x', 1, 'fn f() {')!
	params := '{"textDocument":{"uri":"untitled:x"}}'
	report := client.result[DiagnosticReport](protocol.pull_method, params)!
	previous := '{"textDocument":{"uri":"untitled:x"},' +
		'"previousResultId":${json2.encode(report.result_id)}}'
	invalid := '{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[{}]}'
	assert client.notify('textDocument/didChange', invalid)! is Notification
	response := client.request(protocol.pull_method, previous)!
	failure := response.outcome as RemoteError
	assert failure.code == -32801
	full := '{"textDocument":{"uri":"untitled:x","version":3},' +
		'"contentChanges":[{"text":"fn f() {}"}]}'
	assert client.notify('textDocument/didChange', full)! is Silent
	updated := client.request(protocol.pull_method, previous)!
	cleared := updated.outcome as Payload
	assert cleared.decode[DiagnosticReport]()!.items?.len == 0
}

fn test_close_restores_disk_diagnostics_and_reopen_has_a_new_result() {
	files := {
		'/x.v': 'fn disk() {'
	}
	config := BuildConfig.from_platform('linux', 'amd64')!
	source := Discovery{ fs: Memory.from_files(files), config: config }
	mut client := Client.start('utf-8', source: source)!
	client.store.set_disk('file:///x.v', 'fn disk() {')!
	client.open('file:///x.v', 1, 'fn overlay() {}')!
	params := '{"textDocument":{"uri":"file:///x.v"}}'
	before := client.result[DiagnosticReport](protocol.pull_method, params)!
	assert before.items?.len == 0
	previous := '{"textDocument":{"uri":"file:///x.v"},' +
		'"previousResultId":${json2.encode(before.result_id)}}'
	client.notify('textDocument/didClose', params)!
	disk := client.result[DiagnosticReport](protocol.pull_method, previous)!
	assert disk.items?.len == 1
	assert disk.result_id != before.result_id
	client.open('file:///x.v', 1, 'fn overlay() {}')!
	after := client.result[DiagnosticReport](protocol.pull_method, previous)!
	assert after.items?.len == 0
	assert after.result_id != before.result_id
}

fn test_workspace_pull_observes_disk_refresh_with_all_editors_closed() {
	caps := '{"textDocument":{"diagnostic":{}},' +
		'"workspace":{"diagnostics":{"refreshSupport":true}}}'
	mut client := Client.initialize(caps)!
	params := '{"previousResultIds":[]}'
	initial := client.request('workspace/diagnostic', params)!
	assert (initial.outcome as Payload).to_json() == '{"items":[]}'
	change := '{"changes":[{"uri":"file:///new.v","type":1}]}'
	note := client.notify('workspace/didChangeWatchedFiles', change)!
	assert (note as Request).method == 'workspace/diagnostic/refresh'
}

fn test_diagnostic_parameters_are_validated_before_analysis() {
	mut client := Client.start('utf-16')!
	client.store.open('x', 1, 'fn f() {}')!
	cases := [
		'[]',
		'{}',
		'{"textDocument":null}',
		'{"textDocument":{}}',
		'{"textDocument":{"uri":123}}',
		'{"textDocument":{"uri":"unknown"}}',
		'{"textDocument":{"uri":"x"},"identifier":1}',
		'{"textDocument":{"uri":"x"},"identifier":"unknown"}',
		'{"textDocument":{"uri":"x"},"previousResultId":1}',
	]
	for params in cases {
		response := client.request(protocol.pull_method, params)!
		failure := response.outcome as RemoteError
		assert failure.code == -32602, params
	}
}

fn test_noop_edits_and_other_files_do_not_invalidate_results() {
	mut client := Client.start('utf-32')!
	client.open('untitled:x', 1, 'fn f() {}')!
	params := '{"textDocument":{"uri":"untitled:x"}}'
	report := client.result[DiagnosticReport](protocol.pull_method, params)!
	client.store.set_disk('file:///other.v', 'fn other() {')!
	change := '{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[]}'
	assert client.notify('textDocument/didChange', change)! is Silent
	previous := '{"textDocument":{"uri":"untitled:x"},' +
		'"previousResultId":${json2.encode(report.result_id)}}'
	second := client.request(protocol.pull_method, previous)!
	unchanged := second.outcome as Payload
	assert unchanged.decode[DiagnosticReport]()!.kind == .unchanged
	other := '{"textDocument":{"uri":"file:///other.v"},' +
		'"previousResultId":${json2.encode(report.result_id)}}'
	last := client.request(protocol.pull_method, other)!
	third := last.outcome as Payload
	assert third.decode[DiagnosticReport]()!.kind == .full
}

fn test_semantic_diagnostics_compare_values_and_refresh_imported_signatures() {
	mut client := Client.start('utf-16')!
	lib := client.store.set_disk('untitled:lib', 'pub fn take(value int) {}')!
	source := [
		'import lib',
		'struct Box { count int }',
		'fn wrong() int {',
		' mut count := 0',
		" count = 'bad'",
		" lib.take('bad')",
		" _ = Box{count: 'bad'}",
		" return 'bad'",
		'}',
		'fn optional(value ?string) ?int { return value }',
		'fn forward(value ?int) ?int { return value }',
	].join('\n')
	doc := 'untitled:check'
	file := client.store.open(doc, 2, source)!
	dependency := project.Module[FileId]{'lib', [lib]}
	application := project.Module[FileId]{'app', [file]}
	client.modules([dependency, application])
	params := '{"textDocument":{"uri":"${doc}"}}'
	report := client.result[DiagnosticReport](protocol.pull_method, params)!
	items := report.items?
	assert items.map(it.range.start.line) == [4, 5, 6, 7, 9]
	lines := source.split_into_lines()
	for issue in items[..4] {
		assert issue.code == 'semantic.type_mismatch'
		assert issue.message == 'expected `int`, got `string`'
		span := issue.range
		line := lines[span.start.line]
		assert line[span.start.character..span.end.character] == "'bad'"
	}
	option := items.last()
	assert option.code == 'semantic.type_mismatch'
	assert option.message == 'expected `?int`, got `?string`'
	client.store.set_disk('untitled:lib', 'pub fn take(value string) {}')!
	again := '{"textDocument":{"uri":"${doc}"},' +
		'"previousResultId":"${report.result_id}"}'
	current := client.result[DiagnosticReport](protocol.pull_method, again)!
	assert current.items?.map(it.range.start.line) == [4, 6, 7, 9]
}

fn test_assignments_follow_aliases_and_preserve_container_types() {
	source := [
		'type Count = int',
		'type Counts = []Count',
		'type Reply = ?Count',
		'struct Parent { value int }',
		'struct Child { Parent }',
		'struct Box[T] { item T }',
		'fn accept(parent Parent) {}',
		'fn check(child Child, values map[string]Counts) {',
		' accept(child)',
		' _ = values.values().first().first()',
		'}',
		'fn alias(value []int) Counts { return value }',
		'fn widen(value int) f64 { return value }',
		'fn generic[T](value T) bool { return value }',
		'fn keys(value map[string]int) []string { return value.keys() }',
		'fn move_ok(mut src map[int]string) map[int]string {',
		' return src.move()',
		'}',
		'fn fixed_ok(value [2]int) []int { return value }',
		'fn guarded(value ?int) int {',
		' if value != none { return value }',
		' return 0',
		'}',
		'fn nested(value [][]string) []Counts { return value }',
		'fn reply(value ?string) Reply { return value }',
		'fn fixed(value [3]int) [2]int { return value }',
		'fn fixed_bad(value [2]string) []int { return value }',
		'fn mapped(value map[int]bool) map[int]int { return value }',
		'fn move_bad(mut src map[int]int, mut dst map[int]string) {',
		' dst = src.move()',
		'}',
		'fn parent(value Child) Parent { return value }',
		'fn numeric(value []int) []f64 { return value }',
		'fn wrapped(value []int) []?int { return value }',
		'fn unwrapped(value []?int) []int { return value }',
		'fn boxed(value Box[int]) Box[string] { return value }',
		'fn keys_bad(value map[int]bool) []string { return value.keys() }',
	].join('\n')
	mut client := Client.start('utf-16')!
	client.open('untitled:types', 1, source)!
	doc := '{"textDocument":{"uri":"untitled:types"}}'
	report := client.result[DiagnosticReport](protocol.pull_method, doc)!
	items := report.items?
	expected := [
		'expected `[]Counts`, got `[][]string`',
		'expected `Reply`, got `?string`',
		'expected `[2]int`, got `[3]int`',
		'expected `[]int`, got `[2]string`',
		'expected `map[int]int`, got `map[int]bool`',
		'expected `map[int]string`, got `map[int]int`',
		'expected `Parent`, got `Child`',
		'expected `[]f64`, got `[]int`',
		'expected `[]?int`, got `[]int`',
		'expected `[]int`, got `[]?int`',
		'expected `Box[string]`, got `Box[int]`',
		'expected `[]string`, got `[]int`',
	]
	assert items.all(it.code == 'semantic.type_mismatch')
	assert items.map(it.message) == expected
}

fn test_optional_values_follow_branches_and_short_circuit_guards() {
	source := [
		'fn take(value int) bool { return value > 0 }',
		'fn maybe() ?int { return 1 }',
		'fn check(value ?int) int {',
		' if value != none && take(value) { return value }',
		' take(value)',
		' return value',
		'}',
		'fn early(value ?int) int {',
		' if value == none || take(value) { return 0 }',
		' return value',
		'}',
		'fn repeated() int {',
		' value := maybe()',
		' if value != none { take(value) }',
		' return value',
		'}',
		'fn direct() int { return maybe() }',
		'fn checked(items []?int) int { return items[0] or { 0 } }',
	].join('\n')
	mut client := Client.start('utf-16')!
	client.open('untitled:option', 1, source)!
	doc := '{"textDocument":{"uri":"untitled:option"}}'
	report := client.result[DiagnosticReport](protocol.pull_method, doc)!
	items := report.items?
	assert items.map(it.range.start.line) == [4, 5, 14, 16]
	assert items.all(it.message == 'expected `int`, got `?int`')
}

fn test_diagnostic_edits_reuse_only_unchanged_declarations() {
	mut client := Client.start('utf-16')!
	uri := 'untitled:incremental'
	header := 'struct Box { value int }'
	first := 'fn first(box ?Box) int {'
	body := ' if box != none { return box.missing }'
	last := 'fn last() int { return true }'
	middle := 'fn middle() {}'
	lines := [header, first, body, ' return 0', '}', middle, last]
	source := lines.join('\n')
	client.open(uri, 1, source)!
	initial := client.pull(uri, none)!
	assert initial.items?.map(it.range.start.line) == [2, 6]
	assert initial.items?[0].code == 'semantic.unknown_member'
	assert client.pull(uri, none)! == initial
	edited := source.replace('return true', 'return 1')
	client.change(uri, 2, edited)!
	after := client.pull(uri, none)!
	assert after.items? == initial.items?[..1]
	client.change(uri, 3, edited.replace('missing', 'value'))!
	assert client.pull(uri, none)!.items?.len == 0
	client.change(uri, 4, source)!
	assert client.pull(uri, none)!.items? == initial.items?
	replacement := " _ = '😀'\n if box != none { return box.value }"
	shifted := source.replace(body, replacement)
	client.change(uri, 5, shifted)!
	tail := client.pull(uri, none)!.items?
	assert tail.len == 1
	assert tail[0].range.start == Position{7, 23}
	assert tail[0].message == initial.items?[1].message
	client.change(uri, 6, shifted.replace('last() int', 'last() bool'))!
	assert client.pull(uri, none)!.items?.len == 0
}

fn test_parallel_assignment_checks_each_destination() {
	source := [
		'fn f() {',
		"mut n, mut s := 1, 'ok'",
		"n, s = 'wrong', 2",
		"n, s = 3, 'ok'",
		'n, s = reverse()',
		'}',
		"fn reverse() (string, int) { return 'wrong', 2 }",
	].join('\n')
	mut client := Client.initialize('{}')!
	uri := 'untitled:parallel'
	client.store.open(uri, 1, source)!
	params := '{"textDocument":{"uri":"${uri}"}}'
	report := client.result[DiagnosticReport](protocol.pull_method, params)!
	items := report.items?
	expected := [
		'expected `int`, got `string`',
		'expected `string`, got `int`',
	]
	assert items.len == 4
	assert items[..2].map(it.message) == expected
	assert items[2..].map(it.message).sorted() == expected
	assert items.all(it.code == 'semantic.type_mismatch')
	assert items.map(it.range.start.character) == [7, 16, 7, 7]
}

fn test_globals_report_shadowing_and_check_the_declared_type() {
	mut client := Client.start('utf-16')!
	library := '__global counter int'
	lib := client.store.set_disk('untitled:lib', library)!
	content := [
		'import lib as _',
		'fn update() {',
		" counter = 'bad'",
		' counter := 7',
		'}',
	].join('\n')
	uri := 'untitled:globals'
	file := client.store.open(uri, 1, content)!
	dep := project.Module[FileId]{'lib', [lib]}
	app := project.Module[FileId]{'app', [file]}
	client.modules([dep, app])
	params := '{"textDocument":{"uri":"${uri}"}}'
	report := client.result[DiagnosticReport](protocol.pull_method, params)!
	issues := report.items?
	expected := ['semantic.type_mismatch', 'semantic.shadowed_global']
	assert issues.map(it.code) == expected
	assert issues[1].range.start == Position{3, 1}
	assert issues[1].range.end == Position{3, 8}
}

fn test_conditional_enum_results_keep_their_declared_type() {
	source := [
		'enum Tone { red }',
		'enum Light { red }',
		'type Color = Tone',
		'type Either = Tone | Light',
		'fn f(ok bool, t Tone, l Light, c Color) {',
		' mut value := l',
		' value = if ok { t } else { t }',
		' value = if ok { l } else { .red }',
		' mut color := c',
		' color = if ok { t } else { t }',
		' mut either := Either(t)',
		' either = if ok { t } else { t }',
		'}',
	].join('\n')
	mut client := Client.initialize('{}')!
	uri := 'untitled:branches'
	client.store.open(uri, 1, source)!
	params := '{"textDocument":{"uri":"${uri}"}}'
	report := client.result[DiagnosticReport](protocol.pull_method, params)!
	issues := report.items?
	assert issues.len == 1
	issue := issues[0]
	assert issue.range.start.line == 6
	assert issue.code == 'semantic.type_mismatch'
	assert issue.message == 'expected `Light`, got `Tone`'
}

fn test_diagnostics_distinguish_missing_bindings_from_incomplete_receivers() {
	mut client := Client.start('utf-16')!
	library := 'pub fn combine(left int, right int) int { return left + right }'
	exports := library + '\npub const limit = 1'
	lib := client.store.set_disk('untitled:engine', exports)!
	arrays := 'pub struct array { pub: len int }\n' +
		'pub fn copy(mut dst []u8, src []u8) int { return 0 }\n' +
		'pub fn (words []string) joined(sep string) string { return sep }'
	builtin := client.store.set_disk('untitled:builtin', arrays)!
	marked := [
		'import engine as api { ^missing_export, ^limit }',
		'struct App { value int }',
		'enum Mode { ready }',
		'fn f(app App, mode Mode) {',
		" api.combine(^'wrong', 1)",
		' _ = app.^no_field.cascade',
		' app.^no_method()',
		' api.^no_function(1, 2)',
		' _ = App{^no_key: 1}',
		' _ = mode == .^absent',
		' ^unknown_call()',
		' _ = ^unknown_value',
		' _ = api.^combine()',
		' _ = api.^combine(1, 2, 3)',
		' _ = app.^value()',
		' _ = api.combine(1, 2)',
		' _ = api.limit',
		' _ = C.unknown()',
		'}',
		'fn generic[T](x T) { _ = x.unknown }',
		'@[params] struct Options { enabled bool }',
		'fn configured(options Options) {}',
		'fn mixed(options Options, size int) {}',
		'fn options(arg api.^UnknownType) {',
		' configured(^no_option: 1)',
		' configured(enabled: ^2)',
		' configured()',
		' mixed(enabled: true, 7)',
		" mixed(enabled: true, ^'wrong')",
		'}',
		'fn arrays[T](words []string, ints []int, generic []T) {',
		" _ = words.joined(',')",
		" _ = ints.^joined(',')",
		' _ = generic.^missing_length',
		' _ = ints.^first(1)',
		' _ = ints.^map()',
		' _ = ints.sorted()',
		' _ = ints.filter(^2)',
		" _ = ints.repeat(^'wrong')",
		' _ = [App{}].map(it).last().^absent',
		' _ = [App{}][..].first().value',
		'}',
		'fn copies(mut rows []App, mut bytes [4]u8, words []string) {',
		' copy(mut rows[..], rows[1..])',
		" copy(mut bytes, 'text')",
		' copy(mut rows, ^words)',
		" copy(mut rows, ^'wrong')",
		'}',
		'fn types(value ^AbsentType) { _ = ^Undeclared{} }',
		'type Table = map[string]App',
		'fn reserve() Table { return Table{cap: 8} }',
		'type Words = []string',
		'fn inspect(words &Words) { _ = words.joined(",") }',
		'type Count = int',
		'fn bad_call(count Count) { ^count() }',
	]
	source := marked.join('\n').replace('^', '')
	doc := 'untitled:use'
	file := client.store.open(doc, 1, source)!
	client.modules([
		project.Module[FileId]{'engine', [lib]},
		project.Module[FileId]{'builtin', [builtin]},
		project.Module[FileId]{'app', [file]},
	])
	params := '{"textDocument":{"uri":"${doc}"}}'
	report := client.result[DiagnosticReport](protocol.pull_method, params)!
	expected := {
		'AbsentType':     'unknown_type'
		'Undeclared':     'unknown_type'
		'missing_export': 'unknown_export'
		'limit':          'invalid_import'
		"'wrong'":        'type_mismatch'
		'no_field':       'unknown_member'
		'no_method':      'unknown_member'
		'no_key':         'unknown_member'
		'absent':         'unknown_member'
		'unknown_value':  'unknown_name'
		'value':          'not_callable'
		'joined':         'unknown_member'
		'missing_length': 'unknown_member'
		'combine':        'argument_count'
		'first':          'argument_count'
		'map':            'argument_count'
		'words':          'type_mismatch'
		'no_function':    'unknown_export'
		'unknown_call':   'unknown_function'
		'UnknownType':    'unknown_export'
		'no_option':      'unknown_member'
		'count':          'not_callable'
		'2':              'type_mismatch'
	}
	lines := source.split_into_lines()
	mut positions := []Position{}
	for row, marked_line in marked {
		parts := marked_line.split('^')
		mut column := 0
		for prefix in parts[..parts.len - 1] {
			column += prefix.len
			positions << Position{row, column}
		}
	}
	items := report.items?
	assert items.map(it.range.start) == positions
	for issue in items {
		span := issue.range
		line := lines[span.start.line]
		name := line[span.start.character..span.end.character]
		code := expected[name]!
		assert issue.code == 'semantic.${code}', line
		if line.contains('api.combine()') {
			assert issue.message == 'expected at least 2 arguments, got 0'
		}
	}
}
