module rpc

import json2

struct NotificationPacket {
	jsonrpc string = '2.0'
	method  string
	params  ?Payload
}

pub fn (n Notification) encode() string {
	packet := NotificationPacket{
		method: n.method
		params: n.params
	}
	return json2.encode(packet)
}

struct SuccessPacket {
	jsonrpc string = '2.0'
	id      ?Id @[json_null]
	result  Payload
}

struct FailurePacket {
	jsonrpc string = '2.0'
	id      ?Id @[json_null]
	error   RemoteError
}

pub fn (r Response) encode() string {
	if r.outcome is RemoteError {
		packet := FailurePacket{ id: r.id, error: r.outcome }
		return json2.encode(packet)
	}
	payload := r.outcome as Payload
	packet := SuccessPacket{ id: r.id, result: payload }
	mut bytes := []u8{cap: payload.text.len + int(sizeof(SuccessPacket))}
	json2.encode_append(packet, mut bytes)
	length := bytes.len
	bytes << u8(0)
	return unsafe { (&u8(bytes.data)).vstring_with_len(length) }
}
