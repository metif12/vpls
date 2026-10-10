module hir

import encoding.hex
import strings

fn test_signature_numbers_have_canonical_boundaries() {
	expected := {
		u64(0):     '00'
		u64(1):     '01'
		u64(127):   '7f'
		u64(128):   '8001'
		u64(255):   'ff01'
		u64(16383): 'ff7f'
		u64(16384): '808001'
		max_u64:    'ffffffffffffffffff01'
	}
	for number, encoded in expected {
		mut signature := Signature{strings.new_builder(16)}
		signature.number(number)
		assert hex.encode(signature.bytes) == encoded
	}
}
