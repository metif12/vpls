module task

import sync.stdatomic { load_u64, store_u64 }

@[heap]
pub struct Cancellation {
mut:
	state u64
}

pub fn (mut c Cancellation) cancel() {
	store_u64(&c.state, 1)
}

pub fn (c &Cancellation) cancelled() bool {
	return load_u64(&c.state) != 0
}

@[params]
pub struct Control {
pub:
	token ?&Cancellation
}

@[inline]
pub fn (c Control) checkpoint(step int) bool {
	if step & 255 != 0 {
		return false
	}
	token := c.token or { return false }
	return token.cancelled()
}

pub fn (c Control) check() ! {
	if c.checkpoint(0) {
		return error('request cancelled')
	}
}
