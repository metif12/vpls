module main

import os
import strconv

@[flag]
enum Suite {
	all
	protocol
	text
	items
	types
	workspace_lifecycle
	semantic
	reparse
}

const suites = {
	'--protocol':            Suite.protocol
	'--text':                Suite.text
	'--reparse':             Suite.reparse
	'--semantic':            Suite.semantic
	'--items':               Suite.items
	'--types':               Suite.types
	'--workspace-lifecycle': Suite.workspace_lifecycle
}

fn (suite Suite) generate(args []string) ! {
	can_seed := suite in [.all, .reparse, .semantic]
	if args.len > 2 + int(can_seed) { return error('too many arguments') }
	if suite == .workspace_lifecycle && args.len == 0 {
		return error('expected an iteration count')
	}
	iterations := strconv.atoi(args[0] or { '10000' })!
	if iterations <= 0 {
		return error('iterations must be positive')
	}
	default_seed := match suite {
		.workspace_lifecycle { '20261026' }
		else { '24092026' }
	}
	seed := u32(strconv.parse_uint(args[1] or { default_seed }, 10, 32)!)
	campaign := Campaign{iterations, seed}
	campaign.run(suite, args[2] or { '' })!
}

fn Campaign.command(name string, args []string) ! {
	if suite := suites[name] {
		suite.generate(args)!
		return
	}
	if name == '--discovery-corpus' {
		Campaign.discovery_corpus(args)!
		return
	}
	if args.len != 1 {
		return error('${name} expects one path')
	}
	path := args[0]
	if inspect := corpus_checks[name] {
		files := Corpus.discover(path, '.v', '.vsh')!
		inspect.run(files)!
		return
	}
	match name {
		'--replay-reparse' { EditSequence.replay(path)! }
		'--replay-semantic' { SemanticTrace.replay(path)! }
		'--replay-workspace' { WorkspacePlan.replay(path)! }
		'--replay-source' { Campaign.inspect_source(os.read_file(path)!) }
		'--replay' { Campaign.replay(path)! }
		'--source-corpus' { Campaign.source_corpus(path)! }
		'--workspace-corpus' { Campaign.workspace_corpus(path)! }
		'--fixture-corpus' {
			files := Corpus.discover(path, '.vv')!
			files.grammar()!
		}
		else { return error('unknown fuzz command: ${name}') }
	}
}
