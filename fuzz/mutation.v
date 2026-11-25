module main

import rand

struct Mutation {
	check  fn () ! @[required]
	suites Suite
}

const mutations = [
	Mutation{Campaign.protocol_packet, .all | .protocol},
	Mutation{Campaign.text_edits, .all | .text},
	Mutation{Campaign.lex_source, .all},
	Mutation{Campaign.expression, .all},
	Mutation{Campaign.type_expression, .all},
	Mutation{Campaign.source_file, .all},
	Mutation{Campaign.incremental_parse, .all},
	Mutation{Campaign.control_flow, .all},
	Mutation{Campaign.match_expression, .all},
	Mutation{Campaign.effect_statements, .all},
	Mutation{Campaign.handler_expression, .all},
	Mutation{Campaign.function_expression, .all},
	Mutation{Campaign.global_declarations, .all},
	Mutation{Campaign.attributed_declarations, .all},
	Mutation{Campaign.member_attributes, .all},
	Mutation{Campaign.runtime_expression, .all},
	Mutation{Campaign.extended_declarations, .all},
	Mutation{Campaign.grammar_expression, .all},
	Mutation{Campaign.repository_grammar, .all},
	Mutation{Campaign.recovery_sequence, .all},
	Mutation{Campaign.diagnostic_edits, .all},
	Mutation{Campaign.document_symbols, .all},
	Mutation{Campaign.typed_views, .all},
	Mutation{Campaign.selection_ranges, .all},
	Mutation{Campaign.folding_ranges, .all},
	Mutation{Campaign.declaration_items, .all | .items},
	Mutation{Campaign.module_resolution, .all},
	Mutation{Campaign.type_references, .all | .types},
	Mutation{Campaign.type_bindings, .all | .types},
	Mutation{Campaign.type_contexts, .all | .types},
	Mutation{Campaign.signatures, .all | .types},
	Mutation{Campaign.type_hits, .all | .types},
	Mutation{Campaign.type_sources, .all | .types},
	Mutation{Campaign.project_definitions, .all},
	Mutation{Campaign.project_revisions, .all},
	Mutation{Campaign.dependency_revisions, .all},
	Mutation{Campaign.member_memberships, .all},
	Mutation{Campaign.reference_sets, .all},
	Mutation{Campaign.hovers, .all},
	Mutation{Campaign.semantic_tokens, .all},
	Mutation{Campaign.signature_help, .all},
	Mutation{Campaign.type_definitions, .all},
	Mutation{Campaign.interface_implementations, .all},
	Mutation{Campaign.external_type_definitions, .all},
	Mutation{Campaign.workspace_symbols, .all},
	Mutation{Campaign.local_rename, .all},
	Mutation{Campaign.local_completion, .all},
	Mutation{Campaign.workspaces, .all},
	Mutation{Campaign.discovery, .all},
	Mutation{Campaign.workspace_capture, .all},
	Mutation{Campaign.import_contexts, .all},
	Mutation{Campaign.bodies, .all},
	Mutation{Campaign.body_names, .all},
	Mutation{Campaign.regions, .all},
	Mutation{WorkspacePlan.exercise, .workspace_lifecycle},
]

struct Campaign {
	iterations int
	seed       u32
}

fn (c Campaign) run(cases []Mutation) ! {
	rand.seed([c.seed, c.seed >> 16])
	println('iterations=${c.iterations}; seed=${c.seed}')
	for round in 0 .. c.iterations {
		for mutation in cases { mutation.check()! }
		if (round + 1) % 10000 == 0 { println('completed=${round + 1}') }
	}
	println('${c.iterations} iterations passed; cases/iteration=${cases.len}')
}

fn Campaign.mutate(source string) !string {
	mut bytes := source.bytes()
	Campaign.mutate_bytes(mut bytes)!
	return bytes.bytestr()
}

fn Campaign.mutate_bytes(mut bytes []u8) ! {
	index := rand.intn(bytes.len)!
	match rand.intn(4)! {
		0 { bytes[index] = u8(rand.u32()) }
		1 { bytes.delete(index) }
		2 { bytes.insert(index, u8(rand.u32())) }
		else { bytes.trim(index) }
	}
}
