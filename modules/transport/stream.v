module transport

import io { Reader, Writer }
import strings

pub interface Interruptible {
mut:
	stop()
}

pub struct Limits {
pub:
	header_bytes  int = 8192
	content_bytes int = 64 * 1024 * 1024
	buffer_bytes  int = 8192
}

pub struct Config {
pub:
	input        Reader @[required]
	output       Writer @[required]
	limits       Limits
	interruption ?Interruptible
}

@[heap; noinit]
pub struct Stream {
	limits       Limits
	interruption ?Interruptible
mut:
	input  Reader
	output Writer
	frame  strings.Builder
	buffer []u8
	start  int
	end    int
}

pub fn Stream.new(config Config) !&Stream {
	limits := config.limits
	if limits.header_bytes < 4 || limits.content_bytes < 0 {
		return error('invalid frame limits')
	}
	if limits.buffer_bytes <= 0 {
		return error('buffer size must be positive')
	}
	return &Stream{
		input:        config.input
		output:       config.output
		limits:       limits
		interruption: config.interruption
		buffer:       []u8{len: limits.buffer_bytes}
	}
}

@[manualfree]
pub fn (mut s Stream) receive() !string {
	header := s.header()!
	length := header.content_length(s.limits.content_bytes)!
	if length == max_int {
		return error('frame body length overflows storage')
	}
	mut body := []u8{len: length + 1}
	body.trim(length)
	defer {
		unsafe { body.free() }
	}
	count := copy(mut body, s.buffer[s.start..s.end])
	s.start += count
	io.read_exact(mut s.input, mut body[count..]) or {
		if err is io.Eof { return error('truncated frame body') }
		return err
	}
	result := unsafe { tos(&u8(body.data), length) }
	body = []u8{}
	return result
}

pub fn (mut s Stream) send(parts ...string) ! {
	mut size := 0
	for part in parts {
		if part.len > s.limits.content_bytes - size {
			return error('frame body exceeds limit')
		}
		size += part.len
	}
	header := 'Content-Length: ${size}\r\n\r\n'
	if size < s.limits.buffer_bytes {
		s.frame.clear()
		s.frame.ensure_cap(header.len + size)
		s.frame.write_string(header)
		for part in parts { s.frame.write_string(part) }
		return s.write_all(s.frame)
	}
	s.write_all(header)!
	for part in parts { s.write_all(part)! }
}

fn (mut s Stream) header() !Header {
	mut bytes := []u8{cap: 128}
	for bytes.len < s.limits.header_bytes {
		if s.start == s.end { s.refill_header(bytes.len > 0)! }
		ch := s.buffer[s.start]
		s.start++
		if ch > 126 || (ch < 32 && ch !in [`\t`, `\r`, `\n`]) {
			return error('invalid header character')
		}
		bytes << ch
		if bytes.len < 4 || ch != `\n` {
			continue
		}
		end := bytes.len
		line_end := bytes[end - 4] == `\r` && bytes[end - 3] == `\n`
		terminated := line_end && bytes[end - 2] == `\r`
		if terminated {
			return Header(bytes[..bytes.len - 4].bytestr())
		}
	}
	return error('frame header exceeds limit')
}

fn (mut s Stream) refill_header(partial bool) ! {
	s.end = s.input.read(mut s.buffer) or {
		if partial && err is io.Eof {
			return error('truncated frame header')
		}
		return err
	}
	s.start = 0
	if s.end <= 0 || s.end > s.buffer.len {
		return error('reader made no valid progress')
	}
}

fn (mut s Stream) write_all[T](data T) ! {
	bytes := $if T is string {
		unsafe { data.str.vbytes(data.len) }
	} $else {
		data
	}
	mut offset := 0
	for offset < bytes.len {
		count := s.output.write(bytes[offset..])!
		if count <= 0 || count > bytes.len - offset {
			return error('writer made no valid progress')
		}
		offset += count
	}
}

pub fn (mut s Stream) stop() {
	mut input := s.interruption or { return }
	input.stop()
}
