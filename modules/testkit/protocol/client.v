module protocol

import modules.server { Action, RequestContext, Session }
import modules.host { Toolchain }
import json2
import modules.rpc { Codec, Id, Payload, Response }
import modules.text { Position }
import modules.vfs { Store }
import modules.project { RenamePlan, PathRenames, WorkspaceInputs }

pub const save_caps = '{"textDocument":{"synchronization":{"didSave":true}}}'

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
	provider := Toolchain.system()!.workspace
	mut client := &Client{ store: store, session: Session.new(store, provider) }
	uri := json2.encode(root)
	params := '{"rootUri":${uri},"capabilities":${save_caps}}'
	return client.handshake(params)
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
	return client.handshake(params)
}

fn (mut c Client) handshake(params string) !&Client {
	response := c.request('initialize', params)!
	if response.outcome !is Payload { return error(response.encode()) }
	c.notify('initialized', '{}')!
	return &c
}

pub fn (mut c Client) open(uri string, version i32, content string) !Action {
	file := json2.encode(uri)
	body := json2.encode(content)
	params := '{"textDocument":{"uri":${file},"version":${version},' +
		'"languageId":"v","text":${body}}}'
	return c.notify('textDocument/didOpen', params)
}

pub fn (mut c Client) notify(method string, params string) !Action {
	name := json2.encode(method)
	body := '{"jsonrpc":"2.0","method":${name},"params":${params}}'
	return c.session.handle(Codec{}.decode(body)!)
}

pub fn (mut c Client) request(method string, params string,
	context RequestContext) !Response {
	name := json2.encode(method)
	body := '{"jsonrpc":"2.0","id":1,"method":${name},"params":${params}}'
	return c.session.handle(Codec{}.decode(body)!, context) as Response
}

pub fn (mut c Client) result[T](method string, params string) !T {
	reply := c.request(method, params)!
	outcome := reply.outcome
	if outcome !is Payload { return error(reply.encode()) }
	payload := outcome as Payload
	return payload.decode[T]()!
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

pub fn (w &Workspace) resolve_path(path string) !string {
	return path
}

pub fn (w &Workspace) read(uri string) !string {
	if loader := w.loader {
		return loader.read(uri)
	}
	id := w.store.id(uri) or { return error('missing source') }
	return w.store.view(id)!.text.content
}

pub fn (w &Workspace) run_file(uri string) !project.RunFile {
	loader := w.loader or { return error('no configured build target') }
	return loader.run_file(uri)
}

pub fn (w &Workspace) rename_files(moves PathRenames,
	input WorkspaceInputs) !RenamePlan {
	loader := w.loader or { return RenamePlan{} }
	return loader.rename_files(moves, input)
}

pub fn (w &Workspace) discover(entries WorkspaceInputs) !project.Workspace {
	if loader := w.loader { return loader.discover(entries) }
	mut groups := []project.ModuleSet{}
	mut files := project.CapturedSources{}
	for group in w.groups {
		mut modules := project.ModuleSet{}
		for input in group {
			uris := input.files.map(w.store.uri(it)!)
			modules << project.Module[string]{input.path, uris}
			for uri in uris { files[uri] = project.CapturedFile{} }
		}
		groups << modules
	}
	for uri in entries.files {
		if uri in files { continue }
		input := project.Module[string]{uri, [uri]}
		groups << project.ModuleSet([input])
		files[uri] = project.CapturedFile{}
	}
	return project.Workspace{ groups: groups, files: files, local: files.keys() }
}

pub fn (w &Workspace) imports(uri string,
	inputs project.ImportInputs) !project.ImportLookup {
	if loader := w.loader { return loader.imports(uri, inputs) }
	caller := w.store.id(uri) or { return project.ImportModules{} }
	mut paths := project.ImportModules{}
	mut modules := []project.Module[vfs.FileId]{}
	for group in w.groups {
		if group.any(caller in it.files) { modules << group }
	}
	for item in modules {
		if caller in item.files { continue }
		path := item.path.identity()
		paths[path] = item.files.map(w.store.uri(it)!)
	}
	return paths
}
