module main

import os
import io { Reader, Writer }
import modules.rpc { Codec }
import modules.server { Server }
import modules.stdio
import modules.transport

fn main() {
	unbuffer_stdout()
	input := Reader(stdio.Input{})
	output := Writer(os.stdout())
	config := transport.Config{ input: input, output: output }
	stream := transport.Stream.new(config) or {
		eprintln(err)
		exit(1)
	}
	mut app := Server.new(stream, Codec{})
	code := app.run() or {
		eprintln(err)
		exit(1)
	}
	exit(code)
}
