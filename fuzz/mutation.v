module main

import rand

fn Campaign.mutate(input []u8) ![]u8 {
	mut bytes := input.clone()
	index := rand.intn(bytes.len)!
	match rand.intn(4)! {
		0 { bytes[index] = u8(rand.u32()) }
		1 { bytes.delete(index) }
		2 { bytes.insert(index, u8(rand.u32())) }
		else { bytes.trim(index) }
	}
	return bytes
}
