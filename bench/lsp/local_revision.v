module main

import modules.project { Membership, Module }
import modules.rpc { Payload }
import modules.testkit.protocol { Client }
import modules.text { Edit }
import modules.vfs { FileId }
import strings

fn (b Benchmark) run_local_revisions() ! {
	for size in [10, 1000] {
		b.local_revisions(size)!
	}
}

fn (b Benchmark) local_revisions(size int) ! {
	mut content := strings.new_builder(size * 64)
	for slot in 0 .. size {
		content.write_string('fn item${slot}(n int) int { return n + 1 }\n')
	}
	content.write_string('fn probe(value int) int { return value }')
	original := content.str()
	forms := [original, '\n' + original]
	mut client := Client.initialize('{}')!
	uri := 'untitled:local-revision'
	id := client.store.open(uri, 1, original)!
	modules := [Module[FileId]{'app', [id]}]
	client.session.set_modules(Membership.new(modules)!)
	batch := Benchmark{int_max(1, b.iterations / 100)}
	mut sampling := Sampling{ iterations: batch.iterations }
	mut version := i32(1)
	mut checksum := u64(0)
	for sampling.next() {
		version++
		variant := version % 2
		edit := Edit{ text: forms[variant] }
		client.store.change(uri, version, [edit], .utf16)!
		line := size + variant
		params := '{"textDocument":{"uri":"${uri}"},' +
			'"position":{"line":${line},"character":35}}'
		response := client.request('textDocument/hover', params)!
		payload := response.outcome as Payload
		encoded := payload.to_json()
		assert encoded.contains('parameter value int')
		checksum += u64(encoded.len)
	}
	label := 'local-revision/${size}/edit-hover'
	batch.report(label, sampling.elapsed[1..])
	println('${label} checksum=${checksum}')
}
