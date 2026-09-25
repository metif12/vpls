module lexer

fn (mut s Scanner) punctuation() Kind {
	start := s.offset
	maximum := match s.source[start] {
		`>` { 4 }
		`<`, `*`, `.`, `&`, `|` { 3 }
		`:`, `=`, `!`, `+`, `-`, `/`, `%`, `^`, `@`, `#` { 2 }
		else { 1 }
	}
	remaining := s.source.len - start
	for width := int_min(maximum, remaining); width > 1; width-- {
		spelling := unsafe { s.source.substr_unsafe(start, start + width) }
		kind := Kind.compound_punctuation(spelling)
		if kind != .invalid {
			s.offset += width
			return kind
		}
	}
	s.offset++
	kind := match s.source[start] {
		`(` { Kind.left_paren }
		`)` { Kind.right_paren }
		`[` { Kind.left_bracket }
		`]` { Kind.right_bracket }
		`,` { Kind.comma }
		`;` { Kind.semicolon }
		`:` { Kind.colon }
		`.` { Kind.dot }
		`?` { Kind.question }
		`$` { Kind.dollar }
		`~` { Kind.bit_not }
		`+` { Kind.plus }
		`-` { Kind.minus }
		`*` { Kind.star }
		`/` { Kind.slash }
		`%` { Kind.percent }
		`&` { Kind.ampersand }
		`|` { Kind.pipe }
		`^` { Kind.caret }
		`=` { Kind.assign }
		`!` { Kind.bang }
		`<` { Kind.less }
		`>` { Kind.greater }
		else { Kind.invalid }
	}
	if kind != .invalid {
		return kind
	}
	for s.offset < s.source.len {
		if s.source[s.offset] & 0xc0 != 0x80 {
			break
		}
		s.offset++
	}
	s.diagnostics << Diagnostic{.unexpected_character, start, s.offset}
	return kind
}

@[inline]
fn Kind.compound_punctuation(spelling string) Kind {
	return match spelling {
		'&&=' { Kind.logical_and_assign }
		'||=' { Kind.logical_or_assign }
		'>>>=' { Kind.unsigned_shift_assign }
		'>>>' { Kind.unsigned_shift }
		'>>=' { Kind.right_shift_assign }
		'<<=' { Kind.left_shift_assign }
		'**=' { Kind.power_assign }
		'...' { Kind.ellipsis }
		'>>' { Kind.right_shift }
		'<<' { Kind.left_shift }
		'**' { Kind.power }
		'..' { Kind.range }
		':=' { Kind.declare }
		'==' { Kind.equal }
		'!=' { Kind.not_equal }
		'<=' { Kind.less_equal }
		'>=' { Kind.greater_equal }
		'&&' { Kind.logical_and }
		'||' { Kind.logical_or }
		'<-' { Kind.arrow }
		'++' { Kind.increment }
		'--' { Kind.decrement }
		'+=' { Kind.plus_assign }
		'-=' { Kind.minus_assign }
		'*=' { Kind.star_assign }
		'/=' { Kind.slash_assign }
		'%=' { Kind.percent_assign }
		'&=' { Kind.and_assign }
		'|=' { Kind.or_assign }
		'^=' { Kind.xor_assign }
		'@[' { Kind.attribute_start }
		'#[' { Kind.gated_left_bracket }
		else { Kind.invalid }
	}
}
