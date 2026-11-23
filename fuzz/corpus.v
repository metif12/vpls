module main

import os

type Corpus = []string

type CorpusCheck = fn (Corpus) !

const corpus_checks = map[string]CorpusCheck{
	'--diagnostic-corpus':   Corpus.diagnostics
	'--symbol-corpus':       Corpus.symbols
	'--ast-corpus':          Corpus.ast
	'--selection-corpus':    Corpus.selections
	'--folding-corpus':      Corpus.folds
	'--item-corpus':         Corpus.items
	'--resolve-corpus':      Corpus.definitions
	'--type-corpus':         Corpus.types
	'--type-binding-corpus': Corpus.type_bindings
	'--type-context-corpus': Corpus.type_contexts
	'--project-corpus':      Corpus.projects
	'--type-source-corpus':  Corpus.type_sources
	'--signature-corpus':    Corpus.signatures
	'--grammar-corpus':      Corpus.grammar
}

fn Corpus.discover(directory string, extensions ...string) !Corpus {
	mut paths := Corpus([]string{})
	for extension in extensions {
		paths << os.walk_ext(directory, extension)
	}
	paths.sort()
	if paths.len == 0 {
		return error('corpus contains no V sources')
	}
	return paths
}
