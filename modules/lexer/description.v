module lexer

pub fn (k Kind) description() string {
	return match k {
		.eof { 'end of file' }
		.left_paren { "'('" }
		.right_paren { "')'" }
		.left_bracket { "'['" }
		.right_bracket { "']'" }
		.left_brace { "'{'" }
		.right_brace, .interpolation_end { "'}'" }
		.comma { "','" }
		.semicolon { "';'" }
		.colon { "':'" }
		.dollar { "'$'" }
		.pipe { "'|'" }
		.assign { "'='" }
		.declare { "':='" }
		.string_end { 'closing quote' }
		.kw_fn { "'fn'" }
		.kw_in { "'in'" }
		else { k.str().replace('_', ' ') }
	}
}
