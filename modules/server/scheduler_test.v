module server

import modules.testkit.protocol
import modules.task { Cancellation }
import modules.rpc {
	Codec,
	Id,
	Notification,
	Payload,
	RemoteError,
	Request,
	Response,
}
import modules.vfs { Store }

fn test_mailbox_consumes_one_signal_per_batch_without_stale_wakeups() {
	mut mailbox := &Mailbox{ limit: 4 }
	defer { mailbox.ready.destroy() }
	item := InputFailure{error('message'), false}
	for _ in 0 .. 100 {
		idle := mailbox.idle()?
		assert mailbox.put(item, 1)
		assert idle.cancelled()
		assert mailbox.idle() == none
		assert mailbox.put(item, 1)
		mut batch := mailbox.take()
		assert batch.items.len == 2
		assert !mailbox.ready.try_wait()
		mailbox.complete(mut batch)
		assert mailbox.bytes == 0
	}
	for _ in 0 .. 100 {
		pending := spawn mailbox.take()
		assert mailbox.put(item, 1)
		mut batch := pending.wait()
		assert batch.items.len == 1
		assert !mailbox.ready.try_wait()
		mailbox.complete(mut batch)
	}
	mailbox.stop()
}

fn test_cancelled_queries_respond_without_publishing_partial_results() {
	mut store := &Store{}
	id := store.open('untitled:cancelled', 1, 'fn f() {}')!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	mut token := &Cancellation{}
	token.cancel()
	session.documents.files.cancel_with(token)
	params := '{"textDocument":{"uri":"untitled:cancelled"}}'
	body := '{"jsonrpc":"2.0","id":7,"method":"textDocument/documentSymbol",' +
		'"params":${params}}'
	request := Codec{}.decode(body)!
	cancelled := session.handle(request) as Response
	assert (cancelled.outcome as RemoteError).code == -32800
	assert session.documents.files.cached(id) == none
	session.documents.files.cancel_with(&Cancellation{})
	completed := session.handle(request) as Response
	assert completed.outcome is Payload
	assert session.documents.files.cached(id) != none
}

fn test_cancellation_distinguishes_id_types_and_reused_requests() {
	mut inbox := &Mailbox{ limit: 4096 }
	defer { inbox.ready.destroy() }
	number := Request{Id(i32(7)), 'workspace/symbol', none}
	text := Request{Id('7'), 'workspace/symbol', none}
	params := Payload.from(CancelParams{number.id})
	cancel := Notification{'$/cancelRequest', params}
	for message in [number.encode(), text.encode(), cancel.encode()] {
		assert inbox.enqueue(Codec{}, message)
	}
	mut batch := inbox.take()
	first := batch.items[0] as Scheduled
	second := batch.items[1] as Scheduled
	assert first.token?.cancelled()
	assert !second.token?.cancelled()
	assert inbox.enqueue(Codec{}, number.encode())
	inbox.finish(first)
	inbox.finish(second)
	inbox.complete(mut batch)
	assert inbox.enqueue(Codec{}, cancel.encode())
	mut again := inbox.take()
	newer := again.items[0] as Scheduled
	assert newer.token?.cancelled()
	inbox.finish(newer)
	inbox.complete(mut again)
	assert inbox.requests.len == 0
}

fn test_receiver_processes_cancellation_independently_of_dispatch() {
	mut wire := &SchedulerWire{}
	mut messages := &Mailbox{ limit: 4096 }
	defer { messages.ready.destroy() }
	messages.read(Codec{}, wire)
	batch := messages.take().items
	first := batch[0] as Scheduled
	request := first.message as Request
	assert request.id == Id(i32(1))
	assert first.token?.cancelled()
	last := batch[1] as Scheduled
	assert (last.message as Notification).method == 'exit'
	assert batch.len == 2
}

struct SchedulerWire {
mut:
	cursor int
}

fn (mut w SchedulerWire) receive() !string {
	messages := [
		'{"jsonrpc":"2.0","id":1,"method":"workspace/symbol",' +
			'"params":{"query":""}}',
		'{"jsonrpc":"2.0","method":"$/cancelRequest","params":{"id":1}}',
		'{"jsonrpc":"2.0","method":"exit"}',
	]
	message := messages[w.cursor] or { return error('unexpected read') }
	w.cursor++
	return message
}

fn (mut w SchedulerWire) send(parts ...string) ! {
	return error('receiver cannot write ${parts.len} response fragments')
}

fn (mut w SchedulerWire) stop() {
	w.cursor = 3
}

fn test_receiver_cancels_beyond_the_previous_channel_capacity() {
	mut wire := &QueuedWire{}
	mut messages := &Mailbox{ limit: 16384 }
	defer { messages.ready.destroy() }
	messages.read(Codec{}, wire)
	batch := messages.take().items
	assert batch.len == 101
	first := batch[0] as Scheduled
	assert first.token?.cancelled()
	last := batch[100] as Scheduled
	assert (last.message as Notification).method == 'exit'
}

struct QueuedWire {
mut:
	cursor int
}

fn (mut w QueuedWire) receive() !string {
	index := w.cursor
	w.cursor++
	if index < 100 {
		return Request{Id(i32(index)), 'workspace/symbol', none}.encode()
	}
	if index == 100 {
		params := Payload.from(CancelParams{Id(i32(0))})
		return Notification{'$/cancelRequest', params}.encode()
	}
	return Notification{'exit', none}.encode()
}

fn (mut w QueuedWire) send(parts ...string) ! {
	return error('receiver cannot write ${parts.len} response fragments')
}

fn (mut w QueuedWire) stop() {
	w.cursor = 101
}

fn test_pending_byte_budget_terminates_without_blocking_intake() {
	mut mailbox := &Mailbox{ limit: 4 }
	defer { mailbox.ready.destroy() }
	item := InputFailure{error('invalid'), false}
	assert mailbox.put(item, 4)
	assert !mailbox.put(item, 1)
	batch := mailbox.take().items
	assert batch.len == 2
	failure := batch[1] as InputFailure
	assert failure.fatal
	mailbox.stop()
	assert !mailbox.put(item, 0)
}

fn test_pending_budget_includes_the_dispatched_batch() {
	mut mailbox := &Mailbox{ limit: 4 }
	defer { mailbox.ready.destroy() }
	item := InputFailure{error('invalid'), false}
	assert mailbox.put(item, 4)
	mut batch := mailbox.take()
	assert mailbox.bytes == 4
	mailbox.complete(mut batch)
	assert mailbox.bytes == 0
	assert batch.items.len == 0
	assert batch.bytes == 0
	assert mailbox.put(item, 4)
	mut active := mailbox.take()
	assert !mailbox.put(item, 1)
	mailbox.complete(mut active)
	mailbox.stop()
}

@[heap]
struct BlockingWire {
	released chan bool = chan bool{cap: 1}
mut:
	opened  bool
	stopped bool
}

fn (mut w BlockingWire) receive() !string {
	if !w.opened {
		w.opened = true
		return '{"jsonrpc":"2.0","id":1,"method":"initialize",' +
			'"params":{"capabilities":{}}}'
	}
	_ := <-w.released
	return error('receiver stopped')
}

fn (mut w BlockingWire) send(parts ...string) ! {
	assert parts.len > 0
	return error('write failed')
}

fn (mut w BlockingWire) stop() {
	w.stopped = true
	w.released <- true
}

fn test_dispatch_failure_stops_and_joins_the_blocked_receiver() {
	wire := &BlockingWire{}
	store := &Store{}
	session := Session.new(store, protocol.Workspace{ store: store })
	mut app := Server.new(wire, Codec{}, session)
	if _ := app.run() {
		assert false
	} else {
		assert err.msg() == 'write failed'
	}
	assert wire.stopped
	assert wire.released.len == 0
}
