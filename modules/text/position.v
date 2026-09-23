module text

pub enum Encoding {
	utf8
	utf16
	utf32
}

pub struct Position {
pub:
	line      int
	character int
}

pub struct Range {
pub:
	start Position
	end   Position
}

pub struct Edit {
pub:
	range ?Range
	text  string
}

fn (e Encoding) width(leading u8) (int, int) {
	bytes := match true {
		leading < 0x80 { 1 }
		leading < 0xe0 { 2 }
		leading < 0xf0 { 3 }
		else { 4 }
	}
	units := match e {
		.utf8 { bytes }
		.utf16 {
			if bytes == 4 { 2 } else { 1 }
		}
		.utf32 { 1 }
	}
	return bytes, units
}
