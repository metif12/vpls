module stdio

import io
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
	if buffer.len == 0 {
		return 0
	}
	mut descriptor := C.pollfd{ fd: 0, events: C.POLLIN }
	for {
		stopped := input.stopped.cancelled()
		if stopped {
			return io.Eof{}
		}
		ready := C.poll(&descriptor, 1, 25)
		if ready == 0 {
			continue
		}
		if ready < 0 && C.errno == C.EINTR {
			continue
		}
		if ready < 0 {
			return error('stdin poll failed')
		}
		count := int(C.read(0, buffer.data, uint(buffer.len)))
		if count < 0 && C.errno == C.EINTR {
			continue
		}
		if count < 0 {
			return error('stdin read failed')
		}
		if count == 0 {
			return io.Eof{}
		}
		return count
	}
	return io.Eof{}
}
