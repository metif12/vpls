module main

import io { Reader, Writer }
import json2
import modules.rpc { Codec, Id, Request, Response }
import modules.transport
import os
import rand
import strconv
import tests.support.streams { Buffer }

struct Parameters {
	text   string
	values []i32
}

struct Packet[T] {
	jsonrpc string = '2.0'
	id      T
	method  string
	params  Parameters
}

struct Campaign {
	codec Codec = Codec{ max_depth: 32 }
}

fn main() {
	if os.args.len == 3 && os.args[1] == '--source-corpus' {
		Campaign.source_corpus(os.args[2]) or { panic(err) }
		return
	}
	if os.args.len == 3 && os.args[1] == '--replay-source' {
		source := os.read_file(os.args[2]) or { panic(err) }
		Campaign.inspect_source(source)
		return
	}
	if os.args.len == 3 && os.args[1] == '--replay' {
		rand.seed([u32(0), 0])
		bytes := os.read_bytes(os.args[2]) or { panic(err) }
		Campaign{}.inspect(bytes)
		return
	}
	iterations := if os.args.len > 1 {
		strconv.atoi(os.args[1]) or { panic(err) }
	} else {
		10000
	}
	seed := if os.args.len > 2 {
		strconv.parse_uint(os.args[2], 10, 32) or { panic(err) }
	} else {
		u64(24092026)
	}
	assert iterations > 0
	rand.seed([u32(seed), u32(seed >> 16)])
	campaign := Campaign{}
	println('iterations=${iterations}; seed=${seed}')
	for _ in 0 .. iterations {
		campaign.generate() or { panic(err) }
		Campaign.text_edits() or { panic(err) }
		Campaign.lex_source() or { panic(err) }
		Campaign.expression() or { panic(err) }
		Campaign.type_expression() or { panic(err) }
		Campaign.source_file() or { panic(err) }
	}
	println('${iterations} protocol cases passed; seed=${seed}')
	println('${iterations * text_edit_steps} text edits passed')
	println('${iterations * 3} lexer and syntax cases passed')
	println('${iterations} arithmetic expressions passed')
	println('${iterations} generated types and their mutations passed')
	println('${iterations} generated files and their mutations passed')
}

fn (c Campaign) generate() ! {
	mut chars := []rune{}
	alphabet := 'abc {}[]"\\\r\n\t中文😀'.runes()
	for _ in 0 .. rand.intn(96)! {
		chars << alphabet[rand.intn(alphabet.len)!]
	}
	params := Parameters{chars.string(), [i32(rand.u32())]}
	packet := Packet[i32]{ id: i32(rand.u32()), method: 'test', params: params }
	body := json2.encode(packet)
	request := c.codec.decode(body)! as Request
	assert request.id == Id(packet.id)
	payload := request.params or { return error('missing generated params') }
	assert payload.decode[Parameters]()! == params
	buffer := &Buffer{ write_size: 1 + rand.intn(64)! }
	input := Reader(buffer)
	output := Writer(buffer)
	config := transport.Config{ input: input, output: output }
	mut stream := transport.Stream.new(config)!
	stream.send(body)!
	assert c.read_frame(buffer.output)! == body
	c.inspect(c.mutate(body.bytes())!)
	c.inspect(c.mutate(buffer.output)!)
}

fn (c Campaign) inspect(bytes []u8) {
	if message := c.codec.decode(bytes.bytestr()) {
		if message is Request {
			response := Response.success(message.id, false)
			decoded := c.codec.decode(response.encode()) or { panic(err) }
			assert decoded is Response
		}
	}
	if body := c.read_frame(bytes) {
		c.codec.decode(body) or { return }
	}
}

fn (_ Campaign) read_frame(bytes []u8) !string {
	buffer := &Buffer{
		input:     bytes
		read_size: 1 + rand.intn(128)!
	}
	limits := transport.Limits{ header_bytes: 1024, content_bytes: 65536 }
	input := Reader(buffer)
	output := Writer(buffer)
	config := transport.Config{ input: input, output: output, limits: limits }
	mut stream := transport.Stream.new(config)!
	return stream.receive()
}

fn (_ Campaign) mutate(input []u8) ![]u8 {
	mut bytes := input.clone()
	index := rand.intn(bytes.len)!
	match rand.intn(4)! {
		0 { bytes[index] = u8(rand.u32()) }
		1 { bytes.delete(index) }
		2 { bytes.insert(index, u8(rand.u32())) }
		else { bytes.trim(index) }
	}
	return bytes
}
