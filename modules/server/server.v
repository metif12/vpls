module server

import io
import modules.rpc { Codec, Fault, Notification, Response }

pub interface Connection {
mut:
	receive() !string
	send(body string) !
}

@[heap; noinit]
pub struct Server {
	codec Codec
mut:
	connection Connection
	session    &Session
}

pub fn Server.new(connection Connection, codec Codec, session &Session) &Server {
	return &Server{
		connection: connection
		codec:      codec
		session:    session
	}
}

pub fn (mut s Server) run() !int {
	for {
		body := s.connection.receive() or {
			if err is io.Eof {
				return 1
			}
			return err
		}
		message := s.codec.decode(body) or {
			fault := if err is Fault {
				err
			} else {
				Fault{.internal_error, err.msg()}
			}
			response := Response.failure(none, fault)
			s.connection.send(response.encode())!
			continue
		}
		action := s.session.handle(message)
		match action {
			Notification { s.connection.send(action.encode())! }
			Response { s.connection.send(action.encode())! }
			Exit { return action.code }
			Silent {}
		}
	}
	return 1
}
