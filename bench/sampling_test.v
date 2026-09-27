module main

fn test_sampling_counts_warmup_and_measured_operations() {
	mut sampling := Sampling{ iterations: 3 }
	mut counts := []int{len: sampling.elapsed.len}
	for sampling.next() {
		counts[sampling.sample]++
	}
	assert counts == []int{len: 8, init: 3}
	assert sampling.elapsed.len == 8
	finished := sampling.elapsed.clone()
	assert !sampling.next()
	assert sampling.elapsed == finished
}
