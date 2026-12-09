module server

import modules.formatting { DocumentFormatter }
import modules.lsp { FileAnchor, InputRange }
import modules.rpc { Id, Response }
import modules.text { Encoding }
import modules.vfs { View }

struct DocumentJob {
	Registration
	id        Id
	anchor    FileAnchor
	formatter DocumentFormatter
	ranges    ?[]InputRange
}

fn (job DocumentJob) run(view View, encoding Encoding, mut inbox Mailbox) {
	response := if data := job.execute(view, encoding) {
		Response{job.id, data}
	} else {
		Response.failure(job.id, err)
	}
	inbox.put(response, 0)
}

struct ActiveJob {
	DocumentJob
	worker thread
mut:
	failure ?IError
}

fn (mut job ActiveJob) check(session &Session) {
	if job.failure != none { return }
	job.validate(session) or {
		job.failure = err
		if mut token := job.token { token.cancel() }
	}
}

fn (job DocumentJob) validate(session &Session) ! {
	if session.state != .running || job.checkpoint(0) {
		return request_cancelled
	}
	session.documents.validate(job.anchor)!
}

fn (mut s Server) start_jobs(mut inbox Mailbox) ! {
	if mut active := s.active {
		active.check(s.session)
		return
	}
	for !s.pending.is_empty() {
		job := s.pending.pop()!
		job.validate(s.session) or {
			inbox.finish(job.Registration, job.bytes)
			reply := Response.failure(job.id, err)
			s.send(...reply.fragments())!
			continue
		}
		view := s.session.documents.store.view(job.anchor.file)!
		encoding := s.session.documents.encoding
		worker := spawn job.run(view, encoding, mut inbox)
		s.active = &ActiveJob{ DocumentJob: job, worker: worker }
		return
	}
}

fn (mut s Server) completed(result Response, mut inbox Mailbox) !Response {
	mut active := s.active or { return error('no pending operation') }
	active.worker.wait()
	s.active = none
	active.check(s.session)
	inbox.finish(active.Registration, active.bytes)
	if fault := active.failure { return Response.failure(active.id, fault) }
	return result
}
