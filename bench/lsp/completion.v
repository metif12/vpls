module main

import modules.lsp { CompletionList }
import modules.rpc { Codec, Payload, Request, Response }
import modules.testkit.protocol { Client }
import modules.testkit.semantic { LocalModel }
import strings

enum CompletionMode {
	prefix
	recovery
	index
	slice
}

fn (b Benchmark) run_completion() ! {
	batch := b.scaled(100)
	for size in [10, 1000] {
		for mode in [CompletionMode.prefix, .recovery, .index, .slice] {
			batch.completion_size(size, mode)!
		}
	}
}

fn (b Benchmark) completion_size(size int, mode CompletionMode) ! {
	mut builder := strings.new_builder(size * 32)
	builder.write_string('fn f(parameter int) {\n')
	for slot in 0 .. size {
		builder.write_string('local_${slot} := parameter\n')
	}
	opening := match mode {
		.prefix, .recovery { 'use(' }
		.index { 'items[' }
		.slice { 'items[..' }
	}
	closing := match mode {
		.prefix, .recovery { ')' }
		.index, .slice { ']' }
	}
	recovery := mode != .prefix
	builder.write_string(opening)
	start := builder.len
	builder.write_string(if recovery { '' } else { 'local_' })
	offset := builder.len
	builder.write_string(closing + '\n}')
	content := builder.str()
	model := LocalModel.new(content)!
	source := model.project.source(model.id) or {
		return error('missing completion source')
	}
	verified := source.completions(offset, 128)!
	if verified.range.start != start {
		panic('completion: benchmark expectation failed')
	}
	if verified.candidates.len != int_min(128, size + int(recovery)) {
		panic('completion: benchmark expectation failed')
	}
	mut sampling := Sampling{ batch: b }
	mut checksum := u64(0)
	for sampling.next() {
		found := source.completions(offset, 128)!
		checksum += u64(found.candidates.len)
	}
	label := 'completion/${size}/${mode}'
	sampling.report(label)
	println('${label} checksum=${checksum}')
	mut client := Client.initialize('{}')!
	client.store.open('untitled:completion-bench', 1, content)!
	position := model.file.text.position(offset, .utf16)!
	params := '{"textDocument":{"uri":"untitled:completion-bench"},' +
		'"position":{"line":${position.line},' +
		'"character":${position.character}}}'
	packet := '{"jsonrpc":"2.0","id":1,' +
		'"method":"textDocument/completion","params":${params}}'
	request := Codec{}.decode(packet)! as Request
	response := client.session.handle(request) as Response
	report := (response.outcome as Payload).decode[CompletionList]()!
	expected := size + 2 * int(recovery)
	if report.items.len != int_min(128, expected) {
		panic('completion: benchmark expectation failed')
	}
	b.request_sample(mut client.session, request, '${label}/request')
}
