module resolve

pub enum Builtin as u8 {
	boolean
	int_
	i8_
	i16_
	i32_
	i64_
	u8_
	u16_
	u32_
	u64_
	f32_
	f64_
	isize_
	usize_
	character
	rune_
	string_
	void_
	void_pointer
	char_pointer
	byte_pointer
	nil_
	none_
}

const builtin_types = {
	'bool':    Builtin.boolean
	'int':     .int_
	'i8':      .i8_
	'i16':     .i16_
	'i32':     .i32_
	'i64':     .i64_
	'u8':      .u8_
	'u16':     .u16_
	'u32':     .u32_
	'u64':     .u64_
	'f32':     .f32_
	'f64':     .f64_
	'isize':   .isize_
	'usize':   .usize_
	'uint':    .usize_
	'byte':    .u8_
	'char':    .character
	'rune':    .rune_
	'string':  .string_
	'void':    .void_
	'voidptr': .void_pointer
	'charptr': .char_pointer
	'byteptr': .byte_pointer
	'nil':     .nil_
	'none':    .none_
}
