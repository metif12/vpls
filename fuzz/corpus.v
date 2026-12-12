module main

import json2
import rand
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

struct Witness[T] {
mut:
	input T
	cost  int
	hits  u64
}

struct SearchCorpus[T] {
mut:
	slots map[u64]int
	seeds []Witness[T]
}

fn (mut c SearchCorpus[T]) retain(feature u64, sample Witness[T]) bool {
	slot := c.slots[feature] or {
		c.slots[feature] = c.seeds.len
		c.seeds << Witness[T]{ input: sample.input }
		c.seeds.len - 1
	}
	mut seed := &c.seeds[slot]
	known := seed.hits > 0
	seed.hits += sample.hits
	if known && sample.cost >= seed.cost { return false }
	$if T is string {
		seed.input = sample.input.clone()
	} $else {
		seed.input = sample.input
	}
	seed.cost = sample.cost
	return true
}

fn (c &SearchCorpus[T]) parent() ?T {
	if c.seeds.len == 0 || rand.u32() % 4 == 0 { return none }
	return c.sample()
}

fn (c &SearchCorpus[T]) sample() ?T {
	first := rand.intn(c.seeds.len) or { return none }
	if rand.u32() % 4 != 0 { return c.seeds[first].input }
	second := rand.intn(c.seeds.len) or { return none }
	a, b := c.seeds[first], c.seeds[second]
	return if a.hits < b.hits { a.input } else { b.input }
}

fn Campaign.reduce[T](input T, width int, failure IError) T {
	mut smallest := input
	mut start := 0
	for start < smallest.steps.len {
		mut steps := smallest.steps.clone()
		steps.delete_many(start, int_min(width, steps.len - start))
		mut next := T{ ...input, steps: steps }
		start += width
		if !next.reproduces(failure) { continue }
		smallest = next
		start = 0
	}
	return smallest
}

fn Campaign.minimize[T](input T, failure IError) T {
	mut smallest := input
	for width := int_max(1, input.steps.len / 2); width > 0; width /= 2 {
		smallest = Campaign.reduce(smallest, width, failure)
	}
	return smallest
}

fn Campaign.reproduction[T](name string, input T, failure IError) IError {
	mut smallest := Campaign.minimize(input, failure)
	$if T is EditSequence {
		smallest.shrink(failure)
	}
	file := 'vpls-${name}-${os.getpid()}.json'
	path := os.join_path(os.temp_dir(), file)
	os.write_file(path, json2.encode(smallest)) or {
		return error('${failure}: ${err}')
	}
	return error('${failure}\nReplay: fuzz --replay-${name} ${path}')
}
