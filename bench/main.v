module main

import os
import strconv

struct Benchmark {
	iterations int
}

fn main() {
	iterations := if os.args.len > 1 {
		strconv.atoi(os.args[1]) or { panic(err) }
	} else {
		20000
	}
	assert iterations > 0
	benchmark := Benchmark{iterations}
	benchmark.run_protocol() or { panic(err) }
	benchmark.run_text() or { panic(err) }
	benchmark.run_lexer()
	benchmark.run_parser() or { panic(err) }
	benchmark.run_diagnostics() or { panic(err) }
	benchmark.run_symbols() or { panic(err) }
	benchmark.run_ast() or { panic(err) }
	benchmark.run_selections() or { panic(err) }
	benchmark.run_folding() or { panic(err) }
	benchmark.run_items() or { panic(err) }
	benchmark.run_resolve() or { panic(err) }
	benchmark.run_type_refs() or { panic(err) }
	benchmark.run_type_bindings() or { panic(err) }
	benchmark.run_type_navigation() or { panic(err) }
	benchmark.run_type_sources() or { panic(err) }
	benchmark.run_projects() or { panic(err) }
	benchmark.run_workspaces() or { panic(err) }
	benchmark.run_discovery() or { panic(err) }
	benchmark.run_bodies() or { panic(err) }
	benchmark.run_body_names() or { panic(err) }
	benchmark.run_regions() or { panic(err) }
	benchmark.run_concurrency_regions() or { panic(err) }
	benchmark.run_language_regions() or { panic(err) }
	benchmark.run_members() or { panic(err) }
	benchmark.run_value_flows() or { panic(err) }
	benchmark.run_type_shapes() or { panic(err) }
	benchmark.run_callables() or { panic(err) }
	benchmark.run_aliases() or { panic(err) }
	benchmark.run_embeddings() or { panic(err) }
	benchmark.run_references() or { panic(err) }
	benchmark.run_hovers() or { panic(err) }
	benchmark.run_semantic_tokens() or { panic(err) }
	benchmark.run_signature_help() or { panic(err) }
	benchmark.run_type_contexts() or { panic(err) }
	benchmark.run_signatures() or { panic(err) }
}
