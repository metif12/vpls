module main

import time

struct Sampling {
	iterations int @[required]
mut:
	elapsed   []i64 = []i64{len: 8}
	watch     time.StopWatch
	sample    int = -1
	remaining int
}

@[inline]
fn (mut s Sampling) next() bool {
	if s.remaining > 0 {
		s.remaining--
		return true
	}
	if s.sample == s.elapsed.len {
		return false
	}
	if s.sample >= 0 {
		s.elapsed[s.sample] = s.watch.elapsed().nanoseconds()
	}
	s.sample++
	if s.sample == s.elapsed.len {
		return false
	}
	s.remaining = s.iterations - 1
	s.watch.restart()
	return true
}

fn (b Benchmark) report(name string, samples []i64) {
	sorted := samples.sorted()
	median := f64(sorted[sorted.len / 2]) / b.iterations
	slowest := f64(sorted.last()) / b.iterations
	println('${name}: median=${median:.0f} ns/op; slowest=${slowest:.0f} ns/op')
}
