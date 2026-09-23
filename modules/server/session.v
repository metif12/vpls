module server

import json2
import modules.rpc { Fault, Message, Notification, Request, Response }

enum State {
	uninitialized
	initializing
	running
	shutdown
}

pub struct Session {
mut:
	state State
}

pub struct Silent {}

pub struct Exit {
pub:
	code int
}

pub type Action = Exit | Silent | rpc.Response

struct InitializeParams {
	capabilities map[string]json2.Any @[required]
}

struct ServerInfo {
	name    string = 'vpl'
	version string = '0.1.0'
}

struct InitializeResult {
	capabilities map[string]json2.Any
	server_info  ServerInfo @[json: 'serverInfo']
}

pub fn (mut s Session) handle(message Message) Action {
	return match message {
		Request { s.request(message) }
		Notification { s.notification(message) }
		Response { Silent{} }
	}
}

fn (mut s Session) request(request Request) Response {
	if request.method == 'initialize' {
		return s.initialize(request)
	}
	if s.state == .uninitialized || s.state == .initializing {
		fault := Fault{.not_initialized, 'server is not initialized'}
		return Response.failure(request.id, fault)
	}
	if s.state == .shutdown {
		fault := Fault{.invalid_request, 'server is shut down'}
		return Response.failure(request.id, fault)
	}
	if request.method == 'shutdown' {
		if request.params != none {
			fault := Fault{.invalid_params, 'shutdown takes no parameters'}
			return Response.failure(request.id, fault)
		}
		s.state = .shutdown
		return Response.success(request.id, json2.Null{})
	}
	fault := Fault{.method_not_found, 'unknown method: ${request.method}'}
	return Response.failure(request.id, fault)
}

fn (mut s Session) initialize(request Request) Response {
	if s.state != .uninitialized {
		fault := Fault{.invalid_request, 'initialize is only allowed once'}
		return Response.failure(request.id, fault)
	}
	fault := Fault{.invalid_params, 'initialize requires capabilities'}
	params := request.params or {
		return Response.failure(request.id, fault)
	}
	params.decode[InitializeParams]() or {
		return Response.failure(request.id, fault)
	}
	s.state = .initializing
	return Response.success(request.id, InitializeResult{})
}

fn (mut s Session) notification(note Notification) Action {
	if note.method == 'exit' {
		return Exit{if s.state == .shutdown { 0 } else { 1 }}
	}
	if note.method == 'initialized' && s.state == .initializing {
		s.state = .running
	}
	return Silent{}
}
