@[has_globals]
module main

import hash

#flag -fsanitize-coverage=inline-8bit-counters

__global execution_start &u8
__global execution_size int

struct ExecutionCoverage {
mut:
	edges []u64
	seen  []u64
}

@[export: '__sanitizer_cov_8bit_counters_init']
fn ExecutionCoverage.register(start &u8, end &u8) {
	if start == end { return }
	if execution_size > 0 && start != execution_start { C.abort() }
	execution_start = start
	execution_size = int(uint(end) - uint(start))
}

fn ExecutionCoverage.new() !ExecutionCoverage {
	if execution_size == 0 {
		return error('missing execution instrumentation')
	}
	words := (execution_size + 7) / 8
	return ExecutionCoverage{[]u64{len: words}, []u64{len: words}}
}

fn ExecutionCoverage.begin() {
	unsafe { C.memset(execution_start, 0, execution_size) }
}

@[direct_array_access]
fn (mut c ExecutionCoverage) observe() (u64, bool) {
	unsafe { C.memcpy(c.edges.data, execution_start, execution_size) }
	low_bits := u64(0x7f7f7f7f7f7f7f7f)
	mut route := u64(0)
	mut novel := u64(0)
	for index in 0 .. c.edges.len {
		mut counts := c.edges[index]
		if counts == 0 { continue }
		counts |= (counts >> 1) & low_bits
		counts |= (counts >> 2) & u64(0x3f3f3f3f3f3f3f3f)
		counts |= (counts >> 4) & u64(0x0f0f0f0f0f0f0f0f)
		buckets := counts - ((counts >> 1) & low_bits)
		novel |= buckets & ~c.seen[index]
		c.seen[index] |= buckets
		route = hash.wyhash64_c(route ^ u64(index), buckets)
	}
	return route, novel != 0
}

@[direct_array_access]
fn (mut c ExecutionCoverage) merge(edges []u64) ! {
	if c.seen.len != edges.len { return error('invalid coverage map') }
	for index in 0 .. edges.len { c.seen[index] |= edges[index] }
}
