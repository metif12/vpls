module main

import modules.rpc { Codec }
import os
import rand
import strconv

struct Campaign {
	codec Codec = Codec{ max_depth: 32 }
}

fn main() {
	if os.args.len == 3 && os.args[1] == '--fixture-corpus' {
		Campaign.grammar_corpus(os.args[2], ['.vv']) or { panic(err) }
		return
	}
	if os.args.len == 3 && os.args[1] == '--grammar-corpus' {
		Campaign.grammar_corpus(os.args[2], ['.v', '.vsh']) or { panic(err) }
		return
	}
	if os.args.len == 3 && os.args[1] == '--source-corpus' {
		Campaign.source_corpus(os.args[2]) or { panic(err) }
		return
	}
	if os.args.len == 3 && os.args[1] == '--replay-source' {
		source := os.read_file(os.args[2]) or { panic(err) }
		Campaign.inspect_source(source)
		return
	}
	if os.args.len == 3 && os.args[1] == '--replay' {
		rand.seed([u32(0), 0])
		bytes := os.read_bytes(os.args[2]) or { panic(err) }
		Campaign{}.inspect(bytes)
		return
	}
	iterations := if os.args.len > 1 {
		strconv.atoi(os.args[1]) or { panic(err) }
	} else {
		10000
	}
	seed := if os.args.len > 2 {
		strconv.parse_uint(os.args[2], 10, 32) or { panic(err) }
	} else {
		u64(24092026)
	}
	assert iterations > 0
	rand.seed([u32(seed), u32(seed >> 16)])
	campaign := Campaign{}
	println('iterations=${iterations}; seed=${seed}')
	for iteration in 0 .. iterations {
		campaign.generate() or { panic(err) }
		Campaign.text_edits() or { panic(err) }
		Campaign.lex_source() or { panic(err) }
		Campaign.expression() or { panic(err) }
		Campaign.type_expression() or { panic(err) }
		Campaign.source_file() or { panic(err) }
		Campaign.control_flow() or { panic(err) }
		Campaign.match_expression() or { panic(err) }
		Campaign.effect_statements() or { panic(err) }
		Campaign.handler_expression() or { panic(err) }
		Campaign.function_expression() or { panic(err) }
		Campaign.global_declarations() or { panic(err) }
		Campaign.attributed_declarations() or { panic(err) }
		Campaign.member_attributes() or { panic(err) }
		Campaign.runtime_expression() or { panic(err) }
		Campaign.extended_declarations() or { panic(err) }
		Campaign.grammar_expression() or { panic(err) }
		Campaign.recovery_sequence() or { panic(err) }
		if (iteration + 1) % 10000 == 0 {
			println('completed=${iteration + 1}')
		}
	}
	println('${iterations} protocol cases passed; seed=${seed}')
	println('${iterations * text_edit_steps} text edits passed')
	println('${iterations * 3} lexer and syntax cases passed')
	println('${iterations} arithmetic expressions passed')
	println('${iterations} generated types and their mutations passed')
	println('${iterations} generated files and their mutations passed')
	println('${iterations} control flow cases and their mutations passed')
	println('${iterations} match expressions and their mutations passed')
	println('${iterations} effect statements and their mutations passed')
	println('${iterations} handler expressions and their mutations passed')
	println('${iterations} function expressions and their mutations passed')
	println('${iterations} global declarations and their mutations passed')
	println('${iterations} attributed declarations and their mutations passed')
	println('${iterations} member attributes and their mutations passed')
	println('${iterations} runtime expressions and their mutations passed')
	println('${iterations} extended declarations and their mutations passed')
	println('${iterations} composed grammar expressions and mutations passed')
	println('${iterations} recovery token sequences passed')
}
