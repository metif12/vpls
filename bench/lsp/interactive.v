module main

import json2
import modules.host { Workspaces }
import modules.lsp { Location, SymbolInformation }
import modules.rpc { Codec, Payload, Response }
import modules.server { Session, Silent }
import modules.text { Range, Snapshot }
import modules.vfs { Store }
import net.urllib
import os
import time

struct InteractionInput {
	root string
	path string
	base string
}

fn InteractionInput.fixture(size int) !InteractionInput {
	directory := 'vpls-interaction-${os.getpid()}-${size}'
	root := os.join_path(os.temp_dir(), directory)
	os.mkdir(root)!
	os.write_file(root + '/v.mod', "Module { name: 'interaction' }")!
	mut imports := []string{}
	mut declarations := []string{}
	for slot in 0 .. size {
		name := 'dep${slot}'
		path := root + '/' + name
		os.mkdir(path)!
		os.write_file(path + '/item.v', 'module ${name}\npub struct Item {}')!
		imports << 'import ${name}'
		declarations << 'fn use${slot}(item ${name}.Item) {}'
	}
	os.mkdir(root + '/unopened')!
	os.write_file(root + '/unopened/item.v', 'pub struct Unopened {}')!
	header := 'module main\n' + imports.join('\n') + '\n'
	body := 'fn work() {\n mut value := 0\n' +
		' value += 1\n'.repeat(size * 100) + '}\n'
	base := header + declarations.join('\n') + '\n' + body
	path := root + '/main.v'
	os.write_file(path, base)!
	return InteractionInput{root, path, base}
}

enum InteractionEdit {
	tail
	mixed
}

struct Probe {
	content string
	params  string
	target  Location
	outline Location
	uses    []Location
	extra   bool
}

fn Probe.new(base string, uri string, revision int) !Probe {
	if base.contains('benchmark_revision_') {
		return error('source contains reserved benchmark probe names')
	}
	name := if revision % 2 == 0 { 'probe_left' } else { 'probe_right' }
	prefix := '// shifted 中😀\n'.repeat(revision % 3)
	extra := (revision / 10) % 2 == 1
	mut content := base + '\nfn benchmark_revision_probe(seed int) int {\n'
	content += prefix + ' ${name} := seed\n return ${name}\n}\n'
	boundary := content.len
	content += 'fn benchmark_revision_barrier() {}\n'
	if extra { content += 'fn benchmark_revision_extra() {}\n' }
	snapshot := Snapshot.new(content)!
	binding := name + ' := seed'
	declaration := content.last_index(binding) or { return error(name) }
	usage := content.last_index('return ' + name) or { return error(name) }
	start := snapshot.position(declaration, .utf16)!
	end := snapshot.position(declaration + name.len, .utf16)!
	point := snapshot.position(usage + 7, .utf16)!
	finish := snapshot.position(usage + 7 + name.len, .utf16)!
	target := Location{uri, Range{start, end}}
	use := Location{uri, Range{point, finish}}
	params := '{"textDocument":{"uri":${json2.encode(uri)}},' +
		'"position":${json2.encode(point)}}'
	begin := snapshot.position(base.len + 1, .utf16)!
	limit := snapshot.position(boundary, .utf16)!
	outline := Location{uri, Range{begin, limit}}
	return Probe{content, params, target, outline, [target, use], extra}
}

fn (p Probe) parameters(method string) string {
	context := ',"context":{"includeDeclaration":true}}'
	uri := json2.encode(p.target.uri)
	return match method {
		'workspace/symbol' { '{"query":"benchmark_revision_probe"}' }
		'textDocument/references' { p.params[..p.params.len - 1] + context }
		'textDocument/documentSymbol' { '{"textDocument":{"uri":${uri}}}' }
		else { p.params }
	}
}

fn (p Probe) verify(method string, payload Payload) ! {
	expected := match method {
		'textDocument/definition' { [p.target] }
		'textDocument/references' { p.uses }
		else { return p.verify_symbol(payload) }
	}
	actual := payload.decode[[]Location]()!
	complete := expected.all(it in actual) && actual.all(it in expected)
	if actual.len != expected.len || !complete {
		return error('${method}: incorrect targets: ${payload.to_json()}')
	}
}

fn (p Probe) verify_symbol(payload Payload) ! {
	rows := payload.decode[[]SymbolInformation]()!
	matches := rows.filter(it.name == 'benchmark_revision_probe')
	if matches.len != 1 { return error('expected exactly one probe symbol') }
	if matches[0].location != p.outline {
		return error('incorrect symbol location: ${matches[0].location}')
	}
}

struct Interaction {
	uri string
mut:
	session &Session
	version int = 1
}

fn Interaction.start(input InteractionInput, workspace bool) !Interaction {
	provider := Workspaces.system()!
	mut session := Session.new(Store.new(), provider)
	file_url := urllib.URL{ scheme: 'file', path: input.path }
	root_url := urllib.URL{ scheme: 'file', path: input.root }
	uri := file_url.str()
	root := root_url.str()
	roots := if workspace {
		'{"rootUri":${json2.encode(root)},'
	} else {
		'{"rootUri":null,"workspaceFolders":[],'
	}
	mut client := Interaction{ uri: uri, session: session }
	params := roots + '"capabilities":{}}'
	watch := time.new_stopwatch()
	client.request('initialize', params)!
	println('initialize ns=${watch.elapsed().nanoseconds()}')
	client.notify('initialized', '{}')!
	return client
}

fn (mut c Interaction) request(method string, params string) !Payload {
	body := '{"jsonrpc":"2.0","id":1,"method":${json2.encode(method)},' +
		'"params":${params}}'
	response := c.session.handle(Codec{}.decode(body)!) as Response
	encoded := response.encode()
	if encoded.len == 0 { return error('empty response') }
	outcome := response.outcome
	if outcome is Payload { return outcome }
	return error(response.encode())
}

fn (mut c Interaction) notify(method string, params string) ! {
	body := '{"jsonrpc":"2.0","method":${json2.encode(method)},' +
		'"params":${params}}'
	action := c.session.handle(Codec{}.decode(body)!)
	if action !is Silent { return error('notification rejected: ${method}') }
}

fn (mut c Interaction) open(probe Probe) ! {
	params := '{"textDocument":{"uri":${json2.encode(c.uri)},' +
		'"version":1,"languageId":"v","text":${json2.encode(probe.content)}}}'
	c.notify('textDocument/didOpen', params)!
}

fn (mut c Interaction) measure(method string, probe Probe, change string) !i64 {
	params := probe.parameters(method)
	watch := time.new_stopwatch()
	if change != '' { c.notify('textDocument/didChange', change)! }
	result := c.request(method, params)!
	elapsed := watch.elapsed().nanoseconds()
	probe.verify(method, result)!
	return elapsed
}

fn (mut c Interaction) change(content string, range ?Range) string {
	c.version++
	part := if span := range { '"range":${json2.encode(span)},' } else { '' }
	edit := '{${part}"text":${json2.encode(content)}}'
	return '{"textDocument":{"uri":${json2.encode(c.uri)},' +
		'"version":${c.version}},"contentChanges":[${edit}]}'
}

fn (mut c Interaction) check_extra(probe Probe) ! {
	query := '{"query":"benchmark_revision_extra"}'
	payload := c.request('workspace/symbol', query)!
	rows := payload.decode[[]SymbolInformation]()!
	own := rows.filter(it.location.uri == c.uri)
	if own.len != int(probe.extra) {
		return error('incorrect inserted declaration count')
	}
	if !probe.extra { return }
	snapshot := Snapshot.new(probe.content)!
	name := 'fn benchmark_revision_extra()'
	offset := probe.content.last_index(name) or { return error(name) }
	start := snapshot.position(offset, .utf16)!
	end := snapshot.position(probe.content.len, .utf16)!
	expected := Location{c.uri, Range{start, end}}
	if own[0].location != expected {
		return error('incorrect inserted declaration location')
	}
}

fn (mut c Interaction) edit(input InteractionInput, mut probe Probe,
	revision int, pattern InteractionEdit) !string {
	if pattern == .mixed {
		probe = Probe.new(input.base, c.uri, revision)!
		return c.change(probe.content, none)
	}
	snapshot := Snapshot.new(probe.content)!
	end := snapshot.position(probe.content.len, .utf16)!
	addition := '\n// benchmark edit ${revision}\n'
	probe = Probe{ ...probe, content: probe.content + addition }
	return c.change(addition, Range{end, end})
}

fn (mut c Interaction) run(input InteractionInput, count int, method string,
	pattern InteractionEdit) ! {
	mut probe := Probe.new(input.base, c.uri, 0)!
	c.open(probe)!
	cold := c.measure(method, probe, '')!
	println('${method}/cold ns=${cold}')
	mut samples := []i64{cap: count}
	for _ in 0 .. count {
		samples << c.measure(method, probe, '')!
	}
	Latency.report('${method}/warm', samples)
	samples.clear()
	for revision in 1 .. count + 1 {
		change := c.edit(input, mut probe, revision, pattern)!
		samples << c.measure(method, probe, change)!
		if pattern != .mixed || revision % 10 != 0 { continue }
		c.measure('textDocument/references', probe, '')!
		c.check_extra(probe)!
	}
	Latency.report('${method}/${pattern}-edit', samples)
}

struct Latency {}

fn Latency.percentile(sorted []i64, percentile int) i64 {
	assert sorted.len > 0
	assert percentile > 0 && percentile <= 100
	index := (sorted.len * percentile + 99) / 100 - 1
	return sorted[index]
}

fn Latency.report(label string, samples []i64) {
	sorted := samples.sorted()
	p50 := Latency.percentile(sorted, 50)
	p95 := Latency.percentile(sorted, 95)
	println('${label} n=${sorted.len} p50=${p50} p95=${p95} ns/op')
	println('${label} samples_ns=${samples}')
}

fn (b Benchmark) run_interactive() ! {
	batch := Benchmark{int_max(20, b.iterations / 100)}
	for size in [10, 100] {
		input := InteractionInput.fixture(size)!
		defer { os.rmdir_all(input.root) or { panic(err) } }
		println('interaction modules=${size} bytes=${input.base.len}')
		for workspace in [true, false] {
			batch.interaction_mode(input, workspace)!
		}
	}
}

fn (b Benchmark) interaction_mode(input InteractionInput, workspace bool) ! {
	methods := [
		'textDocument/documentSymbol',
		'textDocument/definition',
		'textDocument/references',
		'workspace/symbol',
	]
	for method in methods {
		println('interaction workspace=${workspace} method=${method}')
		mut client := Interaction.start(input, workspace)!
		client.run(input, b.iterations, method, .tail)!
	}
	println('interaction workspace=${workspace} mixed=true')
	mut mixed := Interaction.start(input, workspace)!
	mixed.run(input, b.iterations, 'textDocument/definition', .mixed)!
	assert os.read_file(input.path)! == input.base
	if !workspace { return }
	payload := mixed.request('workspace/symbol', '{"query":"Unopened"}')!
	symbols := payload.decode[[]SymbolInformation]()!
	assert symbols.len == 1
	assert symbols[0].name == 'Unopened'
	path := input.root + '/unopened/item.v'
	url := urllib.URL{ scheme: 'file', path: path }
	assert symbols[0].location.uri == url.str()
}
