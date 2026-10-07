module lexer

@[noinit]
pub struct Identifier {
pub:
	text string
	name string
}

pub fn Identifier.new(text string) !Identifier {
	escaped := text.starts_with('@')
	name := if escaped { text[1..] } else { text }
	if name.len == 0 || name == '_' || name.starts_with('__') {
		return error('expected a nonreserved identifier')
	}
	if !name[0].is_letter() && name[0] != `_` {
		return error('expected an identifier initial character')
	}
	for c in name {
		if !c.is_alnum() && c != `_` {
			return error('expected an identifier character')
		}
	}
	keyword := Kind.word(name).is_keyword()
	if escaped != keyword {
		return error('only keywords require an identifier escape')
	}
	return Identifier{text, name}
}
