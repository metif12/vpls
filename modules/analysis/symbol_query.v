module analysis

@[noinit]
pub struct SymbolQuery {
	text string
mut:
	prefix []int
}

pub fn SymbolQuery.new(text string) SymbolQuery {
	mut query := SymbolQuery{
		text:   text.to_lower_ascii()
		prefix: []int{len: text.len}
	}
	mut cursor := 1
	mut matched := 0
	for cursor < text.len {
		position := cursor
		value := query.text[position]
		cursor, matched = query.advance(cursor, matched, value)
		query.prefix[position] = matched
	}
	return query
}

pub fn (q &SymbolQuery) matches(name string) bool {
	if q.text.len > name.len {
		return false
	}
	mut cursor := 0
	mut matched := 0
	for cursor < name.len && matched != q.text.len {
		value := name[cursor]
		folded := value + u8(value.is_capital()) * (`a` - `A`)
		cursor, matched = q.advance(cursor, matched, folded)
	}
	return matched == q.text.len
}

@[inline]
fn (q &SymbolQuery) advance(cursor int, matched int, value u8) (int, int) {
	return match true {
		q.text[matched] == value { cursor + 1, matched + 1 }
		matched > 0 { cursor, q.prefix[matched - 1] }
		else { cursor + 1, 0 }
	}
}
