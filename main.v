module main

import modules.server { Server, Session }
import os
import io { Writer }
import modules.rpc { Codec }
import modules.host { Toolchain }
import modules.stdio
import modules.transport
import modules.vfs { Store }

fn main() {
	unbuffer_stdout()
	input := &stdio.Input{}
	output := Writer(os.stdout())
	config := transport.Config{
		input:        input
		output:       output
		interruption: transport.Interruptible(input)
	}
	stream := transport.Stream.new(config) or {
		eprintln(err)
		exit(1)
	}
	store := &Store{}
	tools := Toolchain.system() or {
		eprintln(err)
		exit(1)
	}
	session := Session.new(store, tools.workspace, tools.formatter)
	mut app := Server.new(stream, Codec{}, session)
	code := app.run() or {
		eprintln(err)
		exit(1)
	}
	exit(code)
}
