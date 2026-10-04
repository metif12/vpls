module main

import io { Reader, Writer }
import modules.rpc { Codec, Id, Request, Response }
import modules.transport
import os
import strconv
import modules.testkit.streams { Buffer }
import time

struct Benchmark {
	iterations int
}

fn main() {
	iterations := if os.args.len > 1 {
		strconv.atoi(os.args[1]) or { panic(err) }
	} else {
		20000
	}
	assert iterations > 0
	benchmark := Benchmark{iterations}
	benchmark.run() or { panic(err) }
	benchmark.run_text() or { panic(err) }
	benchmark.run_lexer()
	benchmark.run_parser() or { panic(err) }
	benchmark.run_diagnostics() or { panic(err) }
	benchmark.run_symbols() or { panic(err) }
	benchmark.run_ast() or { panic(err) }
	benchmark.run_selections() or { panic(err) }
	benchmark.run_folding() or { panic(err) }
	benchmark.run_items() or { panic(err) }
	benchmark.run_resolve() or { panic(err) }
	benchmark.run_type_refs() or { panic(err) }
	benchmark.run_type_bindings() or { panic(err) }
	benchmark.run_type_navigation() or { panic(err) }
	benchmark.run_type_sources() or { panic(err) }
	benchmark.run_projects() or { panic(err) }
	benchmark.run_workspaces() or { panic(err) }
	benchmark.run_discovery() or { panic(err) }
	benchmark.run_bodies() or { panic(err) }
	benchmark.run_body_names() or { panic(err) }
	benchmark.run_regions() or { panic(err) }
	benchmark.run_concurrency_regions() or { panic(err) }
	benchmark.run_language_regions() or { panic(err) }
	benchmark.run_members() or { panic(err) }
	benchmark.run_value_flows() or { panic(err) }
	benchmark.run_type_shapes() or { panic(err) }
	benchmark.run_callables() or { panic(err) }
	benchmark.run_type_contexts() or { panic(err) }
	benchmark.run_signatures() or { panic(err) }
}

fn (b Benchmark) run() ! {
	body := '{"jsonrpc":"2.0","id":42,"method":"textDocument/hover",' +
		'"params":{"textDocument":{"uri":"file:///main.v"},' +
		'"position":{"line":10,"character":3}}}'
	codec := Codec{}
	response := Response.success(Id(i32(42)), '中文😀')
	mut decode_samples := []i64{len: 8}
	mut encode_samples := []i64{len: 8}
	mut frame_samples := []i64{len: 8}
	mut checksum := 0
	for sample in 0 .. decode_samples.len {
		mut watch := time.new_stopwatch()
		checksum += b.decode_batch(codec, body)!
		decode_samples[sample] = watch.elapsed().nanoseconds()
		watch.restart()
		checksum += b.encode_batch(response)
		encode_samples[sample] = watch.elapsed().nanoseconds()
		frame_samples[sample] = b.framing(body)!
	}
	b.report('decode', decode_samples[1..])
	b.report('encode', encode_samples[1..])
	b.report('framing', frame_samples[1..])
	println('checksum=${checksum}; iterations/sample=${b.iterations}')
}

fn (b Benchmark) decode_batch(codec Codec, body string) !int {
	mut checksum := 0
	for _ in 0 .. b.iterations {
		message := codec.decode(body)! as Request
		checksum += message.method.len
	}
	return checksum
}

fn (b Benchmark) encode_batch(response Response) int {
	mut checksum := 0
	for _ in 0 .. b.iterations {
		checksum += response.encode().len
	}
	return checksum
}

fn (b Benchmark) framing(body string) !i64 {
	frame := 'Content-Length: ${body.len}\r\n\r\n${body}'
	buffer := &Buffer{ input: frame.repeat(b.iterations).bytes() }
	input := Reader(buffer)
	output := Writer(buffer)
	config := transport.Config{ input: input, output: output }
	mut stream := transport.Stream.new(config)!
	watch := time.new_stopwatch()
	for _ in 0 .. b.iterations {
		assert stream.receive()! == body
	}
	return watch.elapsed().nanoseconds()
}

fn (b Benchmark) report(name string, samples []i64) {
	sorted := samples.sorted()
	median := f64(sorted[sorted.len / 2]) / b.iterations
	slowest := f64(sorted.last()) / b.iterations
	println('${name}: median=${median:.0f} ns/op; slowest=${slowest:.0f} ns/op')
}
