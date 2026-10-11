module main

import os
import strconv

struct Benchmark {
	iterations int
}

fn main() {
	Benchmark.run(os.args) or { panic(err) }
}

fn Benchmark.run(args []string) ! {
	iterations := if args.len > 1 {
		strconv.atoi(args[1])!
	} else {
		20000
	}
	assert iterations > 0
	benchmark := Benchmark{iterations}
	benchmark.run_protocol()!
	benchmark.run_text()!
	benchmark.run_lexer()
	benchmark.run_parser()!
	benchmark.run_reparses()!
	benchmark.run_diagnostics()!
	benchmark.run_symbols()!
	benchmark.run_ast()!
	benchmark.run_selections()!
	benchmark.run_folding()!
	benchmark.run_items()!
	benchmark.run_resolve()!
	benchmark.run_type_refs()!
	benchmark.run_type_bindings()!
	benchmark.run_type_navigation()!
	benchmark.run_type_sources()!
	benchmark.run_projects()!
	benchmark.run_project_revisions()!
	benchmark.run_local_revisions()!
	benchmark.run_workspaces()!
	benchmark.run_discovery()!
	benchmark.run_bodies()!
	benchmark.run_body_names()!
	benchmark.run_regions()!
	benchmark.run_concurrency_regions()!
	benchmark.run_language_regions()!
	benchmark.run_members()!
	benchmark.run_value_flows()!
	benchmark.run_type_shapes()!
	benchmark.run_callables()!
	benchmark.run_aliases()!
	benchmark.run_embeddings()!
	benchmark.run_references()!
	benchmark.run_hovers()!
	benchmark.run_semantic_tokens()!
	benchmark.run_signature_help()!
	benchmark.run_type_definitions()!
	benchmark.run_workspace_symbols()!
	benchmark.run_rename()!
	benchmark.run_completion()!
	benchmark.run_type_contexts()!
	benchmark.run_signatures()!
	benchmark.run_interactive()!
}
