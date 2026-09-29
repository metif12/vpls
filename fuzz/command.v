module main

import os

fn Campaign.command(args []string) !bool {
	if args.len < 3 {
		return false
	}
	if args.len > 3 && args[1] != '--discovery-corpus' {
		return false
	}
	path := args[2]
	match args[1] {
		'--replay' { Campaign.replay(path)! }
		'--discovery-corpus' { Campaign.discovery_corpus(args[2..])! }
		'--replay-source' { Campaign.inspect_source(os.read_file(path)!) }
		'--diagnostic-corpus' { Campaign.diagnostic_corpus(path)! }
		'--symbol-corpus' { Campaign.symbol_corpus(path)! }
		'--ast-corpus' { Campaign.ast_corpus(path)! }
		'--selection-corpus' { Campaign.selection_corpus(path)! }
		'--folding-corpus' { Campaign.folding_corpus(path)! }
		'--item-corpus' { Campaign.item_corpus(path)! }
		'--resolve-corpus' { Campaign.resolve_corpus(path)! }
		'--type-corpus' { Campaign.type_corpus(path)! }
		'--type-binding-corpus' { Campaign.type_binding_corpus(path)! }
		'--type-context-corpus' { Campaign.type_context_corpus(path)! }
		'--project-corpus' { Campaign.project_corpus(path)! }
		'--workspace-corpus' { Campaign.workspace_corpus(path)! }
		'--type-source-corpus' { Campaign.type_source_corpus(path)! }
		'--signature-corpus' { Campaign.signature_corpus(path)! }
		'--fixture-corpus' { Campaign.grammar_corpus(path, ['.vv'])! }
		'--grammar-corpus' { Campaign.grammar_corpus(path, ['.v', '.vsh'])! }
		'--source-corpus' { Campaign.source_corpus(path)! }
		else { return false }
	}
	return true
}
