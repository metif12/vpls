module main

import json2
import os
import strconv
import time

struct Client {
mut:
	process &os.Process
	pending string
}

fn Client.start() Client {
	mut process := os.new_process(@VMODROOT + '/build/vpl')
	process.set_redirect_stdio()
	process.run()
	return Client{ process: process }
}

fn (mut c Client) send(body string) {
	header := 'Content-Length: ${body.len}\r\n\r\n'
	c.process.stdin_write(header[..7])
	c.process.stdin_write(header[7..] + body)
}

fn (mut c Client) response() !map[string]json2.Any {
	watch := time.new_stopwatch()
	for watch.elapsed() < 3 * time.second {
		if c.process.is_pending(.stdout) {
			c.pending += c.process.stdout_read()
		}
		if end := c.pending.index('\r\n\r\n') {
			length := strconv.atoi(c.pending[..end].all_after(':').trim_space())!
			start := end + 4
			if c.pending.len >= start + length {
				body := c.pending[start..start + length]
				c.pending = c.pending[start + length..]
				return json2.decode[map[string]json2.Any](body)!
			}
		}
		time.sleep(time.millisecond)
	}
	return error('server did not respond while stdin remained open')
}

fn (mut c Client) wait() !int {
	watch := time.new_stopwatch()
	for c.process.is_alive() {
		if watch.elapsed() > 3 * time.second {
			return error('server did not exit')
		}
		time.sleep(time.millisecond)
	}
	c.process.wait()
	return c.process.code
}

fn (mut c Client) close() {
	if c.process.is_alive() {
		c.process.signal_kill()
	}
	c.process.wait()
	c.process.close()
}

fn test_stdio_interactive_lifecycle() {
	mut client := Client.start()
	defer { client.close() }
	client.send('{"jsonrpc":"2.0","id":0,"method":"before"}')
	early := client.response()!
	error := early['error']! as map[string]json2.Any
	assert error['code']!.int() == -32002
	init := '{"jsonrpc":"2.0","id":"你好","method":"initialize",' +
		'"params":{"capabilities":{}}}'
	client.send(init)
	initialized := client.response()!
	assert initialized['id']! as string == '你好'
	result := initialized['result']! as map[string]json2.Any
	assert result['capabilities']! is map[string]json2.Any
	client.send('{"jsonrpc":"2.0","method":"initialized","params":{}}')
	client.send('{"jsonrpc":"2.0","method":"unknown"}')
	client.send('{"jsonrpc":"2.0","id":"","method":"shutdown"}')
	shutdown := client.response()!
	assert shutdown['id']! as string == ''
	assert shutdown['result']! is json2.Null
	client.send('{"jsonrpc":"2.0","method":"exit"}')
	assert client.wait()! == 0
	assert client.process.stderr_slurp() == ''
	assert client.pending == ''
}

fn test_exit_without_shutdown_is_unsuccessful() {
	mut client := Client.start()
	defer { client.close() }
	client.send('{"jsonrpc":"2.0","method":"exit"}')
	assert client.wait()! == 1
	assert client.process.stdout_slurp() == ''
}
