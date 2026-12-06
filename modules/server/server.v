module server

import datatypes { Queue }
import io
import sync
import modules.task { Cancellation, Control }
import modules.lsp { LogMessage }
import modules.rpc {
	Codec,
	Id,
	Message,
	Notification,
	Request,
	Response,
}

pub interface Connection {
mut:
	receive() !string
	send(parts ...string) !
	stop()
}

struct Outbox {
mut:
	wire    Connection
	failure ?IError
}

fn (mut out Outbox) send(parts ...string) ! {
	if failed := out.failure { return failed }
	out.wire.send(...parts) or {
		out.failure = err
		return err
	}
}

@[heap; noinit]
pub struct Server {
	Outbox
	codec Codec
pub mut:
	max_pending_bytes int = 64 * 1024 * 1024
mut:
	session &Session
	failed  ?WorkspaceVersion
	pending Queue[DocumentJob]
	active  ?&ActiveJob
}

pub fn Server.new(connection Connection, codec Codec, session &Session) &Server {
	return &Server{
		Outbox:  Outbox{ wire: connection }
		codec:   codec
		session: session
	}
}

pub fn (mut s Server) run() !int {
	if s.max_pending_bytes <= 0 {
		return error('invalid pending byte budget')
	}
	mut messages := &Mailbox{ limit: s.max_pending_bytes }
	receiver := spawn messages.read(s.codec, s.wire)
	defer {
		messages.stop()
		if active := s.active { active.worker.wait() }
		s.wire.stop()
		receiver.wait()
		messages.ready.destroy()
	}
	for {
		result := s.dispatch(mut messages)!
		if result is Exit {
			return result.code
		}
		s.start_jobs(mut messages)!
		s.maintain(mut messages)!
	}
	return 1
}

fn (mut s Server) maintain(mut messages Mailbox) ! {
	if s.session.state != .running { return }
	mut d := &s.session.documents
	version := d.workspace_version()
	imports := s.session.pending_imports()
	stale := d.needs_warmup(version) || imports != none
	warm := stale && s.failed != ?WorkspaceVersion(version)
	publications := d.publications(version)
	if !warm && publications == none { return }
	token := messages.idle() or { return }
	d.files.cancel_with(token)
	defer { d.files.cancel_with(none) }
	if mut publisher := publications {
		publisher.update(mut d, mut s.Outbox)!
	}
	if !warm || token.cancelled() { return }
	s.session.prime_workspace(imports) or {
		if token.cancelled() { return }
		s.failed = version
		log := LogMessage{ message: 'workspace indexing: ${err}' }
		s.send(Notification.packet('window/logMessage', log))!
	}
}

fn (mut s Server) dispatch(mut messages Mailbox) !DispatchResult {
	mut batch := messages.take()
	defer { messages.complete(mut batch) }
	for input in batch.items {
		action := s.process(input, mut messages)!
		if action is DocumentJob {
			s.pending.push(action)
			batch.bytes -= action.bytes
			continue
		}
		match action {
			Request { s.send(action.encode())! }
			Notification { s.send(action.encode())! }
			Response { s.send(...action.fragments())! }
			Exit { return action }
			else {}
		}
	}
	return Silent{}
}

fn (mut s Server) process(input Incoming, mut messages Mailbox) !Action {
	if input is InputFailure {
		if input.fatal && input.error is io.Eof { return Exit{1} }
		if input.fatal { return input.error }
		return Response.failure(none, input.error)
	}
	if input is Response { return s.completed(input, mut messages)! }
	scheduled := input as Scheduled
	context := RequestContext{
		Control:    scheduled.Control
		output:     &s.Outbox
		background: scheduled.Registration
	}
	action := s.session.handle(scheduled.message, context)
	if action !is DocumentJob { messages.finish(scheduled.Registration, 0) }
	return action
}

type DispatchResult = Exit | Silent

struct Registration {
	Control
	key   string
	bytes int
}

struct Scheduled {
	Registration
	message Message
}

struct InputFailure {
	error IError
	fatal bool
}

type Incoming = InputFailure | Scheduled | rpc.Response

struct IncomingBatch {
mut:
	items []Incoming
	bytes int
}

@[heap]
struct Mailbox {
	limit int
	ready &sync.Semaphore = sync.new_semaphore()
mut:
	mutex      sync.Mutex
	requests   map[string]&Cancellation
	background ?&Cancellation
	pending    IncomingBatch
	bytes      int
	closed     bool
}

fn Mailbox.key(id Id) string {
	return match id {
		i32 { 'n${id}' }
		string { 's${id}' }
	}
}

struct CancelParams {
	id Id
}

fn (mut r Mailbox) cancel(note Notification) {
	payload := note.params or { return }
	params := payload.decode[CancelParams]() or { return }
	r.mutex.lock()
	defer { r.mutex.unlock() }
	mut token := r.requests[Mailbox.key(params.id)] or { return }
	token.cancel()
}

fn (mut r Mailbox) finish(item Registration, released int) {
	token := item.token or { return }
	r.mutex.lock()
	defer { r.mutex.unlock() }
	r.bytes -= released
	current := r.requests[item.key] or { return }
	if voidptr(current) == voidptr(token) {
		r.requests.delete(item.key)
	}
}

fn (mut r Mailbox) close_requests() {
	r.closed = true
	for _, mut token in r.requests { token.cancel() }
	r.requests.clear()
}

fn (mut m Mailbox) read[T](codec Codec, input T) {
	mut connection := input
	for {
		body := connection.receive() or {
			failure := Incoming(InputFailure{err, true})
			m.put(failure, 0)
			return
		}
		if !m.enqueue(codec, body) {
			return
		}
	}
}

fn (mut m Mailbox) enqueue(codec Codec, body string) bool {
	message := codec.decode(body) or {
		failure := Incoming(InputFailure{err, false})
		return m.put(failure, body.len)
	}
	if message is Notification && message.method == '$/cancelRequest' {
		m.cancel(message)
		return true
	}
	scheduled := if message is Request {
		key := Mailbox.key(message.id)
		control := Control{ token: &Cancellation{} }
		Scheduled{Registration{control, key, body.len}, message}
	} else {
		Scheduled{ message: message }
	}
	if !m.put(scheduled, body.len) { return false }
	return !(message is Notification && message.method == 'exit')
}

fn (mut m Mailbox) idle() ?&Cancellation {
	m.mutex.lock()
	defer { m.mutex.unlock() }
	if m.closed || m.pending.items.len > 0 { return none }
	token := &Cancellation{}
	m.background = token
	return token
}

fn (mut m Mailbox) put(input Incoming, bytes int) bool {
	m.mutex.lock()
	if m.closed {
		m.mutex.unlock()
		return false
	}
	if mut token := m.background {
		token.cancel()
		m.background = none
	}
	wake := m.pending.items.len == 0
	defer {
		m.mutex.unlock()
		if wake { m.ready.post() }
	}
	if bytes > m.limit - m.bytes {
		failure := error('pending messages exceed byte budget')
		m.pending.items << InputFailure{failure, true}
		m.close_requests()
		return false
	}
	m.pending.items << input
	m.pending.bytes += bytes
	m.bytes += bytes
	if input is Scheduled {
		token := input.token or { return true }
		if mut previous := m.requests[input.key] { previous.cancel() }
		m.requests[input.key] = token
	}
	return true
}

fn (mut m Mailbox) take() IncomingBatch {
	m.ready.wait()
	m.mutex.lock()
	batch := m.pending
	m.pending = IncomingBatch{}
	m.mutex.unlock()
	return batch
}

fn (mut m Mailbox) stop() {
	m.mutex.lock()
	defer { m.mutex.unlock() }
	m.close_requests()
	m.pending = IncomingBatch{}
	m.bytes = 0
}

fn (mut m Mailbox) complete(mut batch IncomingBatch) {
	bytes := batch.bytes
	unsafe { batch.items.free() }
	batch = IncomingBatch{}
	m.mutex.lock()
	defer { m.mutex.unlock() }
	m.bytes -= bytes
}
