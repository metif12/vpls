module transport

import io { Reader, Writer }

pub struct Limits {
pub:
	header_bytes  int = 8192
	content_bytes int = 64 * 1024 * 1024
	buffer_bytes  int = 8192
}

pub struct Config {
pub:
	input  Reader @[required]
	output Writer @[required]
	limits Limits
}

@[heap; noinit]
pub struct Stream {
	limits Limits
mut:
	input  Reader
	output Writer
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
		input:  config.input
		output: config.output
		limits: limits
		buffer: []u8{len: limits.buffer_bytes}
	}
}

pub fn (mut s Stream) receive() !string {
	header := s.header()!
	length := header.content_length(s.limits.content_bytes)!
	mut body := []u8{len: length}
	mut offset := copy(mut body, s.buffer[s.start..s.end])
	s.start += offset
	for offset < length {
		count := s.input.read(mut body[offset..]) or {
			if err is io.Eof {
				return error('truncated frame body')
			}
			return err
		}
		if count <= 0 || count > length - offset {
			return error('reader made no valid progress')
		}
		offset += count
	}
	return body.bytestr()
}

pub fn (mut s Stream) send(body string) ! {
	if body.len > s.limits.content_bytes {
		return error('frame body exceeds limit')
	}
	header := 'Content-Length: ${body.len}\r\n\r\n'
	s.write_all(header)!
	s.write_all(body)!
}

fn (mut s Stream) header() !Header {
	mut bytes := []u8{cap: 128}
	for bytes.len < s.limits.header_bytes {
		ch := s.next_byte() or {
			if err is io.Eof && bytes.len != 0 {
				return error('truncated frame header')
			}
			return err
		}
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
			return Header{bytes[..bytes.len - 4].bytestr()}
		}
	}
	return error('frame header exceeds limit')
}

fn (mut s Stream) next_byte() !u8 {
	if s.start == s.end {
		s.end = s.input.read(mut s.buffer)!
		s.start = 0
		if s.end <= 0 || s.end > s.buffer.len {
			return error('reader made no valid progress')
		}
	}
	ch := s.buffer[s.start]
	s.start++
	return ch
}

fn (mut s Stream) write_all(text string) ! {
	bytes := unsafe { text.str.vbytes(text.len) }
	mut offset := 0
	for offset < bytes.len {
		count := s.output.write(bytes[offset..])!
		if count <= 0 || count > bytes.len - offset {
			return error('writer made no valid progress')
		}
		offset += count
	}
}
