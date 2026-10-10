module main

import io { Reader, Writer }
import json2
import modules.rpc { Id, Payload, Request, Response }
import modules.testkit.io as iokit { Buffer }
import modules.transport
import os
import rand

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

fn Campaign.replay(path string) ! {
	rand.seed([u32(0), 0])
	bytes := os.read_bytes(path)!
	campaign := Campaign{}
	campaign.inspect(bytes)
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
	reply := Response.success(Id(params.text), params)
	decoded := c.codec.decode(reply.encode())! as Response
	id := decoded.id or { panic('missing response id') }
	assert id == Id(params.text)
	result := decoded.outcome as Payload
	assert result.decode[Parameters]()! == params
	buffer := &Buffer{ write_size: 1 + rand.intn(64)! }
	input := Reader(buffer)
	output := Writer(buffer)
	config := transport.Config{ input: input, output: output }
	mut stream := transport.Stream.new(config)!
	stream.send(body)!
	assert Campaign.read_frame(buffer.output)! == body
	c.inspect(Campaign.mutate(body.bytes())!)
	c.inspect(Campaign.mutate(buffer.output)!)
}

fn (c Campaign) inspect(bytes []u8) {
	body := Campaign.read_frame(bytes) or { bytes.bytestr() }
	message := c.codec.decode(body) or { return }
	if message !is Request {
		return
	}
	response := Response.success(message.id, false)
	decoded := c.codec.decode(response.encode()) or { panic(err) }
	assert decoded is Response
}

fn Campaign.read_frame(bytes []u8) !string {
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
