module lexer

@[noinit]
pub struct Identifier {
pub:
	text string
	name string
}

pub fn Identifier.new(text string) !Identifier {
	name := Identifier.unescape(text)
	escaped := name.len != text.len
	if name.len == 0 || name == '_' || name.starts_with('__') {
		return error('expected a nonreserved identifier')
	}
	if !name.is_identifier() { return error('expected an identifier') }
	keyword := Kind.word(name).is_keyword()
	if escaped != keyword {
		return error('only keywords require an identifier escape')
	}
	return Identifier{text, name}
}

pub fn Identifier.unescape(text string) string {
	return if text.starts_with('@') {
		text.substr_unsafe(1, text.len)
	} else {
		text
	}
}

pub fn Identifier.may_occur(source string, name string) bool {
	if !name.is_identifier() { return source.contains(name) }
	anchor := int_max(0, name.last_index_u8(`_`))
	key := name.substr_unsafe(anchor, name.len)
	mut start := anchor
	for {
		at := source.index_after_(key, start)
		if at < 0 { return false }
		end := at + key.len
		start = at + 1
		after := if end < source.len { source[end] } else { u8(0) }
		if after.is_alnum() || after == `_` { continue }
		if anchor == 0 || source.substr_unsafe(at - anchor, end) == name {
			return true
		}
	}
	return false
}
