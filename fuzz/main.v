module main

import modules.rpc { Codec }
import os
import rand
import strconv

struct Campaign {
	codec Codec = Codec{ max_depth: 32 }
}

fn main() {
	handled := Campaign.command(os.args) or { panic(err) }
	if handled {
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
		Campaign.diagnostic_edits() or { panic(err) }
		Campaign.document_symbols() or { panic(err) }
		Campaign.typed_views() or { panic(err) }
		Campaign.selection_ranges() or { panic(err) }
		Campaign.folding_ranges() or { panic(err) }
		Campaign.declaration_items() or { panic(err) }
		Campaign.module_resolution() or { panic(err) }
		Campaign.type_references() or { panic(err) }
		Campaign.type_bindings() or { panic(err) }
		Campaign.type_contexts() or { panic(err) }
		Campaign.signatures() or { panic(err) }
		Campaign.type_hits() or { panic(err) }
		Campaign.type_sources() or { panic(err) }
		Campaign.project_definitions() or { panic(err) }
		Campaign.reference_sets() or { panic(err) }
		Campaign.hovers() or { panic(err) }
		Campaign.semantic_tokens() or { panic(err) }
		Campaign.signature_help() or { panic(err) }
		Campaign.workspaces() or { panic(err) }
		Campaign.discovery() or { panic(err) }
		Campaign.bodies() or { panic(err) }
		Campaign.body_names() or { panic(err) }
		Campaign.regions() or { panic(err) }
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
	println('${iterations} enum, SQL and reflection navigation models passed')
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
	println('${iterations * diagnostic_edit_steps} diagnostic edits passed')
	println('${iterations} symbol outlines and truncations passed')
	println('${iterations} typed signatures and mutations passed')
	println('${iterations * 2} selection batches and coordinate reports passed')
	println('${iterations * 2} folding reports and source mutations passed')
	println('${iterations} declaration snapshots and mutations passed')
	println('${iterations} module scopes, imports and mutations passed')
	println('${iterations} type reference graphs and mutations passed')
	println('${iterations} type binding contexts and mutations passed')
	println('${iterations} declaration type contexts and mutations passed')
	println('${iterations} callable signatures and mutations passed')
	println('${iterations} type name hits and mutations passed')
	println('${iterations} file type sources and mutations passed')
	println('${iterations} project definitions and mutations passed')
	println('${iterations} reference sets and mutations passed')
	println('${iterations} hover models and mutations passed')
	println('${iterations} semantic token models and mutations passed')
	println('${iterations} signature help models and mutations passed')
	println('${iterations} workspace configurations and refreshes passed')
	println('${iterations} lexical scopes and body mutations passed')
	println('${iterations} select, lock and asm scope combinations passed')
	println('${iterations} body name dependencies and mutations passed')
	println('${iterations} initializer and aggregate regions passed')
	println('${iterations} import graphs and manifest mutations passed')
}
