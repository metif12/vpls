module protocol

import modules.server { Action, Session }
import json2
import modules.rpc { Codec, Payload, Response }
import modules.vfs { Store }

@[heap; noinit]
pub struct Client {
pub:
	store &Store
pub mut:
	session &Session
}

pub fn Client.start(encoding string) !&Client {
	capabilities := '{"general":' +
		'{"positionEncodings":[${json2.encode(encoding)}]},' +
		'"textDocument":{"diagnostic":{}}}'
	return Client.initialize(capabilities)
}

pub fn Client.initialize(capabilities string) !&Client {
	store := Store.new()
	mut client := &Client{store, Session.new(store)}
	params := '{"capabilities":${capabilities}}'
	response := client.request('initialize', params)!
	assert response.outcome is Payload
	client.notify('initialized', '{}')!
	return client
}

pub fn (mut c Client) notify(method string, params string) !Action {
	name := json2.encode(method)
	body := '{"jsonrpc":"2.0","method":${name},"params":${params}}'
	return c.session.handle(Codec{}.decode(body)!)
}

pub fn (mut c Client) request(method string, params string) !Response {
	name := json2.encode(method)
	body := '{"jsonrpc":"2.0","id":1,"method":${name},"params":${params}}'
	return c.session.handle(Codec{}.decode(body)!) as Response
}
