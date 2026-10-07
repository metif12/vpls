module lexer

pub enum Kind as u8 {
	eof
	invalid
	bom
	whitespace
	line_comment
	block_comment
	shebang
	directive
	identifier
	number
	character
	raw_string
	string_start
	string_text
	string_end
	interpolation_start
	interpolation_end
	left_paren
	right_paren
	left_bracket
	right_bracket
	left_brace
	right_brace
	comma
	semicolon
	colon
	dot
	question
	dollar
	bit_not
	plus
	minus
	star
	slash
	percent
	ampersand
	pipe
	caret
	assign
	bang
	less
	greater
	unsigned_shift_assign
	unsigned_shift
	right_shift_assign
	left_shift_assign
	power_assign
	ellipsis
	right_shift
	left_shift
	power
	range
	declare
	equal
	not_equal
	less_equal
	greater_equal
	logical_and
	logical_or
	logical_and_assign
	logical_or_assign
	arrow
	increment
	decrement
	plus_assign
	minus_assign
	star_assign
	slash_assign
	percent_assign
	and_assign
	or_assign
	xor_assign
	attribute_start
	gated_left_bracket
	kw_as
	kw_asm
	kw_assert
	kw_atomic
	kw_break
	kw_const
	kw_continue
	kw_defer
	kw_dump
	kw_else
	kw_enum
	kw_false
	kw_fn
	kw_for
	kw_global
	kw_go
	kw_goto
	kw_if
	kw_import
	kw_in
	kw_interface
	kw_is
	kw_isreftype
	kw_likely
	kw_lock
	kw_match
	kw_module
	kw_mut
	kw_nil
	kw_none
	kw_offsetof
	kw_or
	kw_pub
	kw_return
	kw_rlock
	kw_select
	kw_shared
	kw_sizeof
	kw_spawn
	kw_static
	kw_struct
	kw_true
	kw_type
	kw_typeof
	kw_union
	kw_unlikely
	kw_unsafe
	kw_volatile
}

pub fn (k Kind) is_trivia() bool {
	return k in [.bom, .whitespace, .line_comment, .block_comment, .shebang]
}

pub fn (k Kind) is_keyword() bool {
	value := u8(k)
	return value >= u8(Kind.kw_as) && value <= u8(Kind.kw_volatile)
}

pub fn Kind.word(word string) Kind {
	return match word {
		'as' { .kw_as }
		'asm' { .kw_asm }
		'assert' { .kw_assert }
		'atomic' { .kw_atomic }
		'break' { .kw_break }
		'const' { .kw_const }
		'continue' { .kw_continue }
		'defer' { .kw_defer }
		'dump' { .kw_dump }
		'else' { .kw_else }
		'enum' { .kw_enum }
		'false' { .kw_false }
		'fn' { .kw_fn }
		'for' { .kw_for }
		'__global' { .kw_global }
		'go' { .kw_go }
		'goto' { .kw_goto }
		'if' { .kw_if }
		'import' { .kw_import }
		'in' { .kw_in }
		'interface' { .kw_interface }
		'is' { .kw_is }
		'isreftype' { .kw_isreftype }
		'_likely_' { .kw_likely }
		'lock' { .kw_lock }
		'match' { .kw_match }
		'module' { .kw_module }
		'mut' { .kw_mut }
		'nil' { .kw_nil }
		'none' { .kw_none }
		'__offsetof' { .kw_offsetof }
		'or' { .kw_or }
		'pub' { .kw_pub }
		'return' { .kw_return }
		'rlock' { .kw_rlock }
		'select' { .kw_select }
		'shared' { .kw_shared }
		'sizeof' { .kw_sizeof }
		'spawn' { .kw_spawn }
		'static' { .kw_static }
		'struct' { .kw_struct }
		'true' { .kw_true }
		'type' { .kw_type }
		'typeof' { .kw_typeof }
		'union' { .kw_union }
		'_unlikely_' { .kw_unlikely }
		'unsafe' { .kw_unsafe }
		'volatile' { .kw_volatile }
		else { .identifier }
	}
}
