module stdio

import io
import os
import modules.task { Cancellation }

#include <poll.h>
#include <unistd.h>
#include <errno.h>

struct C.pollfd {
	fd      int
	events  i16
	revents i16
}

fn C.poll(fds &C.pollfd, count uint, timeout int) int
fn C.read(fd int, buffer voidptr, count uint) int

pub struct Input {
	stopped &Cancellation = &Cancellation{}
}

pub fn (mut input Input) stop() {
	input.stopped.cancel()
}

pub fn (mut input Input) read(mut buffer []u8) !int {
	if buffer.len == 0 { return 0 }
	mut descriptor := C.pollfd{ fd: 0, events: C.POLLIN }
	for {
		stopped := input.stopped.cancelled()
		if stopped { break }
		ready := C.poll(&descriptor, 1, 25)
		if ready == 0 { continue }
		mut count := ready
		if ready > 0 { count = C.read(0, buffer.data, uint(buffer.len)) }
		if count > 0 { return count }
		if count == 0 { break }
		if C.errno != C.EINTR { return os.last_error() }
	}
	return io.Eof{}
}
