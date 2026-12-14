module lexer

@[noinit]
pub struct Pattern {
	prefix []int
	text   string
}

pub fn Pattern.folded(name string) Pattern {
	value := name.to_lower_ascii()
	mut prefix := []int{len: value.len}
	mut matched := 0
	for cursor in 1 .. value.len {
		byte := value[cursor]
		for matched > 0 && byte != value[matched] {
			matched = prefix[matched - 1]
		}
		matched += int(byte == value[matched])
		prefix[cursor] = matched
	}
	return Pattern{prefix, value}
}

pub fn (p &Pattern) contains(content string) bool {
	if content.len < p.text.len { return false }
	if p.text.len == 0 { return true }
	last := p.text[p.text.len - 1]
	if !content.contains_u8(last) {
		if !last.is_letter() { return false }
		if !content.contains_u8(last - (`a` - `A`)) { return false }
	}
	mut matched := 0
	for value in content {
		byte := value + u8(value.is_capital()) * (`a` - `A`)
		for matched > 0 && byte != p.text[matched] {
			matched = p.prefix[matched - 1]
		}
		matched += int(byte == p.text[matched])
		if matched == p.text.len {
			return true
		}
	}
	return false
}
