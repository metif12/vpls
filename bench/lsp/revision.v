module main

import modules.project { Module }
import modules.rpc { Payload }
import modules.testkit.protocol { Client }
import modules.text { Edit }
import modules.vfs { FileId }

fn (b Benchmark) session_revisions(size int) ! {
	mut client := Client.initialize('{}')!
	uri := 'untitled:session-revision'
	content := 'fn read(value int) int { return value }'
	id := client.store.open(uri, 1, content)!
	mut files := [id]
	for slot in 0 .. size {
		path := 'file:///dependency-${slot}.v'
		files << client.store.set_disk(path, 'struct Item${slot} {}')!
	}
	modules := [Module[FileId]{'app', files}]
	client.modules(modules)
	mut sampling := Sampling{ batch: b.scaled(100) }
	mut version := i32(1)
	mut checksum := u64(0)
	point := content.last_index('value') or { panic('missing value') }
	for sampling.next() {
		version++
		line := version % 2
		prefix := '\n'.repeat(line)
		edit := Edit{ text: prefix + content }
		client.store.change(uri, version, [edit], .utf16)!
		params := '{"textDocument":{"uri":"${uri}"},' +
			'"position":{"line":${line},"character":${point}}}'
		response := client.request('textDocument/hover', params)!
		payload := response.outcome as Payload
		encoded := payload.to_json()
		if !encoded.contains('parameter value int') {
			panic('revision: benchmark expectation failed')
		}
		checksum += u64(encoded.len)
	}
	label := 'session/${size}/edit-hover'
	sampling.report(label)
	println('${label} checksum=${checksum}')
}
