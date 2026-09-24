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
}

fn (b Benchmark) run() ! {
	body := '{"jsonrpc":"2.0","id":42,"method":"textDocument/hover",' +
		'"params":{"textDocument":{"uri":"file:///main.v"},' +
		'"position":{"line":10,"character":3}}}'
	codec := Codec{}
	response := Response.success(Id(i32(42)), '中文😀')
	mut decode_samples := []i64{}
	mut encode_samples := []i64{}
	mut frame_samples := []i64{}
	mut checksum := 0
	for sample in 0 .. 8 {
		mut watch := time.new_stopwatch()
		for _ in 0 .. b.iterations {
			message := codec.decode(body)! as Request
			checksum += message.method.len
		}
		decode_elapsed := watch.elapsed().nanoseconds()
		watch.restart()
		for _ in 0 .. b.iterations {
			checksum += response.encode().len
		}
		encode_elapsed := watch.elapsed().nanoseconds()
		frame_elapsed := b.framing(body)!
		if sample == 0 {
			continue
		}
		decode_samples << decode_elapsed
		encode_samples << encode_elapsed
		frame_samples << frame_elapsed
	}
	b.report('decode', decode_samples)
	b.report('encode', encode_samples)
	b.report('framing', frame_samples)
	println('checksum=${checksum}; iterations/sample=${b.iterations}')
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
