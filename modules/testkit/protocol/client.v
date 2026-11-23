module protocol

import modules.lexer { SourceFilter }
import modules.task { Control }
import modules.server { Action, Session }
import modules.host { Workspaces }
import json2
import modules.rpc { Codec, Id, Payload, Response }
import modules.text { Position }
import modules.vfs { Store }
import modules.project
import modules.testkit.semantic

pub struct DocumentMethod {
pub:
	name    string @[required]
	id      Id = i32(1)
	context string
}

pub fn (m DocumentMethod) at(mut session Session, uri string, point Position) Response {
	document := '{"uri":${json2.encode(uri)}}'
	context := if m.context == '' { '' } else { ',"context":' + m.context }
	args := '"textDocument":${document},"position":${json2.encode(point)}'
	packet := '{"jsonrpc":"2.0","id":${json2.encode(m.id)},' +
		'"method":"textDocument/${m.name}","params":{${args}${context}}}'
	message := Codec{}.decode(packet) or { panic(err) }
	return session.handle(message) as Response
}

@[heap; noinit]
pub struct Client {
pub:
	store     &Store
	workspace ?&Workspace
pub mut:
	session &Session
}

pub fn Client.workspace(root ?string) !&Client {
	store := &Store{}
	provider := Workspaces.system()!
	mut client := &Client{ store: store, session: Session.new(store, provider) }
	uri := json2.encode(root)
	params := '{"rootUri":${uri},"capabilities":{}}'
	response := client.request('initialize', params)!
	if response.outcome !is Payload {
		return error('initialization failed')
	}
	client.notify('initialized', '{}')!
	return client
}

pub fn Client.start(encoding string) !&Client {
	capabilities := '{"general":' +
		'{"positionEncodings":[${json2.encode(encoding)}]},' +
		'"textDocument":{"diagnostic":{}}}'
	return Client.initialize(capabilities)
}

@[params]
pub struct ClientOptions {
pub:
	source ?server.WorkspaceSource
}

pub fn Client.initialize(capabilities string, options ClientOptions) !&Client {
	store := &Store{}
	workspace := &Workspace{ store: store }
	provider := options.source or { server.WorkspaceSource(workspace) }
	mut client := &Client{store, workspace, Session.new(store, provider)}
	params := '{"capabilities":${capabilities}}'
	response := client.request('initialize', params)!
	if response.outcome !is Payload {
		return error('initialization failed')
	}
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

pub fn (mut c Client) modules(groups ...[]project.Module[vfs.FileId]) {
	mut workspace := c.workspace or { panic('expected memory workspace') }
	workspace.groups = groups
}

@[heap]
pub struct Workspace {
pub:
	store &Store
pub mut:
	groups [][]project.Module[vfs.FileId]
	loader ?project.Discovery
}

pub fn (w &Workspace) canonical(uri string) !string {
	return uri
}

pub fn (w &Workspace) files(_ []string) ![]string {
	mut uris := []string{}
	for group in w.groups {
		for input in group {
			uris << input.files.map(w.store.uri(it)!)
		}
	}
	return uris
}

pub fn (w &Workspace) select(directories []string) ![]string {
	return w.files(directories)
}

pub fn (w &Workspace) read(uri string) !string {
	if loader := w.loader {
		return loader.fs.read(project.LocalPath.from_uri(uri)!)
	}
	id := w.store.id(uri) or { return error('missing source') }
	return w.store.view(id)!.text.content
}

pub fn (w &Workspace) filter(uri string, control Control, mut scratch []u8) !SourceFilter {
	return SourceFilter.new(w.read(uri)!, control)
}

pub fn (w &Workspace) resolve(uris []string,
	inputs project.SourceInputs) ![]project.Workspace {
	if configured := w.loader {
		loader := project.Discovery{ ...configured, inputs: inputs }
		return loader.discover(uris)
	}
	if w.groups.len > 0 {
		return w.groups.map(semantic.captured(w.store, it)!)
	}
	mut workspaces := []project.Workspace{cap: uris.len}
	for uri in uris {
		id := w.store.id(uri) or { return error('missing source') }
		group := project.Module[vfs.FileId]{uri, [id]}
		workspaces << semantic.captured(w.store, [group])!
	}
	return workspaces
}
