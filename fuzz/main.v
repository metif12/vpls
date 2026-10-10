module main

import modules.rpc { Codec }
import os
import rand
import strconv

struct Campaign {
	codec Codec = Codec{ max_depth: 32 }
}

fn main() {
	Campaign.run(os.args) or { panic(err) }
}

fn Campaign.run(args []string) ! {
	handled := Campaign.command(args)!
	if handled {
		return
	}
	iterations := if args.len > 1 {
		strconv.atoi(args[1])!
	} else {
		10000
	}
	seed := if args.len > 2 {
		strconv.parse_uint(args[2], 10, 32)!
	} else {
		u64(24092026)
	}
	assert iterations > 0
	rand.seed([u32(seed), u32(seed >> 16)])
	campaign := Campaign{}
	println('iterations=${iterations}; seed=${seed}')
	for iteration in 0 .. iterations {
		campaign.generate()!
		Campaign.text_edits()!
		Campaign.lex_source()!
		Campaign.expression()!
		Campaign.type_expression()!
		Campaign.source_file()!
		Campaign.incremental_parse()!
		Campaign.control_flow()!
		Campaign.match_expression()!
		Campaign.effect_statements()!
		Campaign.handler_expression()!
		Campaign.function_expression()!
		Campaign.global_declarations()!
		Campaign.attributed_declarations()!
		Campaign.member_attributes()!
		Campaign.runtime_expression()!
		Campaign.extended_declarations()!
		Campaign.grammar_expression()!
		Campaign.repository_grammar()!
		Campaign.recovery_sequence()!
		Campaign.diagnostic_edits()!
		Campaign.document_symbols()!
		Campaign.typed_views()!
		Campaign.selection_ranges()!
		Campaign.folding_ranges()!
		Campaign.declaration_items()!
		Campaign.module_resolution()!
		Campaign.type_references()!
		Campaign.type_bindings()!
		Campaign.type_contexts()!
		Campaign.signatures()!
		Campaign.type_hits()!
		Campaign.type_sources()!
		Campaign.project_definitions()!
		Campaign.project_revisions()!
		Campaign.reference_sets()!
		Campaign.hovers()!
		Campaign.semantic_tokens()!
		Campaign.signature_help()!
		Campaign.type_definitions()!
		Campaign.external_type_definitions()!
		Campaign.workspace_symbols()!
		Campaign.local_rename()!
		Campaign.local_completion()!
		Campaign.workspaces()!
		Campaign.discovery()!
		Campaign.workspace_capture()!
		Campaign.import_contexts()!
		Campaign.bodies()!
		Campaign.body_names()!
		Campaign.regions()!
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
	println('${iterations} external type navigation revisions passed')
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
	println('${iterations} type definition models and mutations passed')
	println('${iterations} workspace symbol models and mutations passed')
	println('${iterations * 8} incremental parse comparisons passed')
	println('${iterations} local rename models and mutations passed')
	println('${iterations} local completion models and mutations passed')
	println('${iterations} workspace configurations and refreshes passed')
	println('${iterations} lexical scopes and body mutations passed')
	println('${iterations} select, lock and asm scope combinations passed')
	println('${iterations} body name dependencies and mutations passed')
	println('${iterations} initializer and aggregate regions passed')
	println('${iterations} import graphs and manifest mutations passed')
}
