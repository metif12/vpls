module server

import io
import modules.rpc { Codec, Notification, Response }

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
			return if err is io.Eof { 1 } else { err }
		}
		message := s.codec.decode(body) or {
			response := Response.failure(none, err)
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
