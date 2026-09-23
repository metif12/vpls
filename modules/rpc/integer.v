module rpc

import strconv

pub type Integer = i32

pub fn Integer.parse(source string) !Integer {
	start := if source.starts_with('-') { 1 } else { 0 }
	if start == source.len {
		return error('expected a 32-bit integer')
	}
	for i in start .. source.len {
		if !source[i].is_digit() {
			return error('expected a 32-bit integer')
		}
	}
	value := strconv.common_parse_int(source, 10, 32, true, true)!
	return Integer(value)
}
