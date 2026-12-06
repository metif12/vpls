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
	open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":"fn f() {"}}'
	assert client.notify('textDocument/didOpen', open)! is Silent
	params := '{"textDocument":{"uri":"untitled:x"}}'
	initial := client.request('textDocument/diagnostic', params)!
	first := initial.outcome as Payload
	report := first.decode[DiagnosticReport]()!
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
	second := client.request('textDocument/diagnostic', previous)!
	unchanged := second.outcome as Payload
	wire := unchanged.decode[map[string]json2.Any]()!
	assert wire['kind']! as string == 'unchanged'
	assert 'items' !in wire
	change := '{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[{"range":{"start":{"line":0,"character":8},' +
		'"end":{"line":0,"character":8}},"text":"}"}]}'
	assert client.notify('textDocument/didChange', change)! is Silent
	third := client.request('textDocument/diagnostic', previous)!
	updated := third.outcome as Payload
	cleared := updated.decode[DiagnosticReport]()!
	assert cleared.kind == .full
	assert cleared.items?.len == 0
	assert cleared.result_id != report.result_id
}

fn test_diagnostics_reject_lost_synchronization_and_recover() {
	mut client := Client.start('utf-16')!
	open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":"fn f() {"}}'
	client.notify('textDocument/didOpen', open)!
	params := '{"textDocument":{"uri":"untitled:x"}}'
	initial := client.request('textDocument/diagnostic', params)!
	first := initial.outcome as Payload
	report := first.decode[DiagnosticReport]()!
	previous := '{"textDocument":{"uri":"untitled:x"},' +
		'"previousResultId":${json2.encode(report.result_id)}}'
	invalid := '{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[{}]}'
	assert client.notify('textDocument/didChange', invalid)! is Notification
	response := client.request('textDocument/diagnostic', previous)!
	failure := response.outcome as RemoteError
	assert failure.code == -32801
	full := '{"textDocument":{"uri":"untitled:x","version":3},' +
		'"contentChanges":[{"text":"fn f() {}"}]}'
	assert client.notify('textDocument/didChange', full)! is Silent
	updated := client.request('textDocument/diagnostic', previous)!
	cleared := updated.outcome as Payload
	assert cleared.decode[DiagnosticReport]()!.items?.len == 0
}

fn test_close_restores_disk_diagnostics_and_reopen_has_a_new_result() {
	mut client := Client.start('utf-8')!
	mut memory := &Memory{
		directories: {
			'/': []string{}
		}
		contents:    {
			'/x.v': 'fn disk() {'
		}
	}
	config := BuildConfig.from_platform('linux', 'amd64')!
	mut workspace := client.workspace?
	workspace.loader = Discovery{ fs: memory, config: config }
	client.store.set_disk('file:///x.v', 'fn disk() {')!
	open := '{"textDocument":{"uri":"file:///x.v","languageId":"v",' +
		'"version":1,"text":"fn overlay() {}"}}'
	client.notify('textDocument/didOpen', open)!
	params := '{"textDocument":{"uri":"file:///x.v"}}'
	initial := client.request('textDocument/diagnostic', params)!
	first := initial.outcome as Payload
	before := first.decode[DiagnosticReport]()!
	assert before.items?.len == 0
	previous := '{"textDocument":{"uri":"file:///x.v"},' +
		'"previousResultId":${json2.encode(before.result_id)}}'
	client.notify('textDocument/didClose', params)!
	closed := client.request('textDocument/diagnostic', previous)!
	stored := closed.outcome as Payload
	disk := stored.decode[DiagnosticReport]()!
	assert disk.items?.len == 1
	assert disk.result_id != before.result_id
	client.notify('textDocument/didOpen', open)!
	reopened := client.request('textDocument/diagnostic', previous)!
	current := reopened.outcome as Payload
	after := current.decode[DiagnosticReport]()!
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
		response := client.request('textDocument/diagnostic', params)!
		failure := response.outcome as RemoteError
		assert failure.code == -32602, params
	}
}

fn test_noop_edits_and_other_files_do_not_invalidate_results() {
	mut client := Client.start('utf-32')!
	open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":"fn f() {}"}}'
	client.notify('textDocument/didOpen', open)!
	params := '{"textDocument":{"uri":"untitled:x"}}'
	initial := client.request('textDocument/diagnostic', params)!
	first := initial.outcome as Payload
	report := first.decode[DiagnosticReport]()!
	client.store.set_disk('file:///other.v', 'fn other() {')!
	change := '{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[]}'
	assert client.notify('textDocument/didChange', change)! is Silent
	previous := '{"textDocument":{"uri":"untitled:x"},' +
		'"previousResultId":${json2.encode(report.result_id)}}'
	second := client.request('textDocument/diagnostic', previous)!
	unchanged := second.outcome as Payload
	assert unchanged.decode[DiagnosticReport]()!.kind == .unchanged
	other := '{"textDocument":{"uri":"file:///other.v"},' +
		'"previousResultId":${json2.encode(report.result_id)}}'
	last := client.request('textDocument/diagnostic', other)!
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
	response := client.request('textDocument/diagnostic', params)!
	report := (response.outcome as Payload).decode[DiagnosticReport]()!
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
	updated := client.request('textDocument/diagnostic', again)!
	current := (updated.outcome as Payload).decode[DiagnosticReport]()!
	assert current.items?.map(it.range.start.line) == [4, 6, 7, 9]
}

fn test_parallel_assignment_checks_each_destination() {
	source := [
		'fn f() {',
		"mut n, mut s := 1, 'ok'",
		"n, s = 'wrong', 2",
		"n, s = 3, 'ok'",
		'}',
	].join('\n')
	mut client := Client.initialize('{}')!
	uri := 'untitled:parallel'
	client.store.open(uri, 1, source)!
	params := '{"textDocument":{"uri":"${uri}"}}'
	reply := client.request('textDocument/diagnostic', params)!
	report := (reply.outcome as Payload).decode[DiagnosticReport]()!
	items := report.items?
	expected := [
		'expected `int`, got `string`',
		'expected `string`, got `int`',
	]
	assert items.map(it.message) == expected
	assert items.all(it.code == 'semantic.type_mismatch')
	assert items.map(it.range.start.character) == [7, 16]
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
	reply := client.request('textDocument/diagnostic', params)!
	report := (reply.outcome as Payload).decode[DiagnosticReport]()!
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
		'}',
		'fn types(value ^AbsentType) { _ = ^Undeclared{} }',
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
	response := client.request('textDocument/diagnostic', params)!
	report := (response.outcome as Payload).decode[DiagnosticReport]()!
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
