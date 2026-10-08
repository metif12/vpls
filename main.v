module main

import modules.server { Server, Session }
import os
import io { Reader, Writer }
import modules.rpc { Codec }
import modules.host { Workspaces }
import modules.stdio
import modules.transport
import modules.vfs { Store }

fn main() {
	unbuffer_stdout()
	input := Reader(stdio.Input{})
	output := Writer(os.stdout())
	config := transport.Config{ input: input, output: output }
	stream := transport.Stream.new(config) or {
		eprintln(err)
		exit(1)
	}
	store := Store.new()
	workspaces := Workspaces.system() or {
		eprintln(err)
		exit(1)
	}
	session := Session.new(store, workspaces)
	mut app := Server.new(stream, Codec{}, session)
	code := app.run() or {
		eprintln(err)
		exit(1)
	}
	exit(code)
}
