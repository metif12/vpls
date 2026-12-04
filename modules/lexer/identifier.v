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

pub fn Identifier.escape(name string) string {
	if Kind.word(name).is_keyword() { return '@' + name }
	return name
}

pub fn Identifier.unescape(text string) string {
	return if text.starts_with('@') {
		text.substr_unsafe(1, text.len)
	} else {
		text
	}
}

pub fn Identifier.find(source string, name string, from int) ?int {
	if from < 0 || from > source.len - name.len { return none }
	if name == '' { return from }
	if !name.is_identifier() { return source.index_after(name, from) }
	anchor := int_max(0, name.last_index_u8(`_`))
	key := name.substr_unsafe(anchor, name.len)
	mut start := from + anchor
	for {
		at := source.index_after(key, start)?
		end := at + key.len
		start = at + 1
		after := if end < source.len { source[end] } else { u8(0) }
		if after.is_alnum() || after == `_` { continue }
		if anchor == 0 || source.substr_unsafe(at - anchor, end) == name {
			return at - anchor
		}
	}
	return none
}
