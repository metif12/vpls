module main

import modules.testkit.io { Memory }
import modules.project { BuildConfig, Discovery }
import modules.server { Silent }
import json2
import modules.lsp { FullDiagnosticReport, UnchangedDiagnosticReport }
import modules.rpc { Notification, Payload, RemoteError }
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
	report := first.decode[FullDiagnosticReport]()!
	assert report.kind == 'full'
	assert report.items.len == 1
	assert report.items[0].code == 'parser.expected_token'
	assert report.items[0].message == "expected '}'"
	assert report.items[0].range.start == Position{0, 8}
	assert report.items[0].range.end == Position{0, 8}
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
	cleared := updated.decode[FullDiagnosticReport]()!
	assert cleared.kind == 'full'
	assert cleared.items.len == 0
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
	report := first.decode[FullDiagnosticReport]()!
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
	assert cleared.decode[FullDiagnosticReport]()!.items.len == 0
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
	search := []string{}
	mut workspace := client.workspace?
	workspace.loader = Discovery{ fs: memory, config: config, roots: search }
	client.store.set_disk('file:///x.v', 'fn disk() {')!
	open := '{"textDocument":{"uri":"file:///x.v","languageId":"v",' +
		'"version":1,"text":"fn overlay() {}"}}'
	client.notify('textDocument/didOpen', open)!
	params := '{"textDocument":{"uri":"file:///x.v"}}'
	initial := client.request('textDocument/diagnostic', params)!
	first := initial.outcome as Payload
	before := first.decode[FullDiagnosticReport]()!
	assert before.items.len == 0
	previous := '{"textDocument":{"uri":"file:///x.v"},' +
		'"previousResultId":${json2.encode(before.result_id)}}'
	client.notify('textDocument/didClose', params)!
	closed := client.request('textDocument/diagnostic', previous)!
	stored := closed.outcome as Payload
	disk := stored.decode[FullDiagnosticReport]()!
	assert disk.items.len == 1
	assert disk.result_id != before.result_id
	client.notify('textDocument/didOpen', open)!
	reopened := client.request('textDocument/diagnostic', previous)!
	current := reopened.outcome as Payload
	after := current.decode[FullDiagnosticReport]()!
	assert after.items.len == 0
	assert after.result_id != before.result_id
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
	report := first.decode[FullDiagnosticReport]()!
	client.store.set_disk('file:///other.v', 'fn other() {')!
	change := '{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[]}'
	assert client.notify('textDocument/didChange', change)! is Silent
	previous := '{"textDocument":{"uri":"untitled:x"},' +
		'"previousResultId":${json2.encode(report.result_id)}}'
	second := client.request('textDocument/diagnostic', previous)!
	unchanged := second.outcome as Payload
	assert unchanged.decode[UnchangedDiagnosticReport]()!.kind == 'unchanged'
	other := '{"textDocument":{"uri":"file:///other.v"},' +
		'"previousResultId":${json2.encode(report.result_id)}}'
	last := client.request('textDocument/diagnostic', other)!
	third := last.outcome as Payload
	assert third.decode[FullDiagnosticReport]()!.kind == 'full'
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
	report := (response.outcome as Payload).decode[FullDiagnosticReport]()!
	assert report.items.map(it.range.start.line) == [4, 5, 6, 7, 9]
	lines := source.split_into_lines()
	for issue in report.items[..4] {
		assert issue.code == 'semantic.type_mismatch'
		assert issue.message == 'expected `int`, got `string`'
		span := issue.range
		line := lines[span.start.line]
		assert line[span.start.character..span.end.character] == "'bad'"
	}
	option := report.items.last()
	assert option.code == 'semantic.type_mismatch'
	assert option.message == 'expected `?int`, got `?string`'
	client.store.set_disk('untitled:lib', 'pub fn take(value string) {}')!
	again := '{"textDocument":{"uri":"${doc}"},' +
		'"previousResultId":"${report.result_id}"}'
	updated := client.request('textDocument/diagnostic', again)!
	current := (updated.outcome as Payload).decode[FullDiagnosticReport]()!
	assert current.items.map(it.range.start.line) == [4, 6, 7, 9]
}
