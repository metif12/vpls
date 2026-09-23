module stdio

import io
import os

pub struct Input {}

pub fn (mut _ Input) read(mut buffer []u8) !int {
	if buffer.len == 0 {
		return 0
	}
	text, count := os.fd_read(0, buffer.len)
	if count < 0 {
		return error('stdin read failed')
	}
	if count == 0 {
		return io.Eof{}
	}
	unsafe {
		vmemcpy(buffer.data, text.str, count)
		text.free()
	}
	return count
}
