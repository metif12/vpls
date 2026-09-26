module parser

enum Newlines as u8 {
	unrestricted
	statement
}

enum Braces as u8 {
	value
	control
}

struct ExprRules {
	lines   Newlines
	braces  Braces
	stop_in bool
	pattern bool
	fields  bool
	sql     bool
}

const line_expression = ExprRules{ lines: .statement }
const head_expression = ExprRules{ lines: .statement, braces: .control }
const iterator_expression = ExprRules{
	lines:   .statement
	braces:  .control
	stop_in: true
}
const pattern_expression = ExprRules{
	lines:   .statement
	braces:  .control
	pattern: true
}
const field_expression = ExprRules{ lines: .statement, fields: true }
const sql_expression = ExprRules{ sql: true }
