module main

import modules.syntax { Tree }
import modules.testkit.protocol { Client, DiagnosticModel }
import modules.testkit.semantic {
	ItemModel,
	TypeModel,
	ResolveModel,
	TypeBindingModel,
	TypeSourceModel,
}
import modules.testkit.syntax as syntaxkit { AstModel }
import modules.text { Snapshot }
import modules.analysis { File, Outline }
import modules.resolve { World }
import modules.project { Module }
import modules.vfs { FileId }
import modules.parser { ParseBuffer }
import modules.hir { Registry, Surface }
import json2
import rand
import os

type Corpus = []string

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

fn (paths Corpus) grammar() ! {
	mut clean := 0
	mut bytes := i64(0)
	mut lexical := 0
	mut diagnostics := 0
	for path in paths {
		parsed := Campaign.inspect_grammar_file(path)!
		bytes += parsed.tree.source.len
		lexical += parsed.lexical.len
		diagnostics += parsed.diagnostics.len
		valid := parsed.lexical.len == 0 && parsed.diagnostics.len == 0
		clean += int(valid)
	}
	println('files=${paths.len}; clean=${clean}; bytes=${bytes}')
	println('lexical=${lexical}; syntax=${diagnostics}')
}

fn (paths Corpus) diagnostics() ! {
	mut client := Client.start('utf-16')!
	mut count := 0
	for path in paths {
		source := os.read_file(path)!
		client.store.set_disk('untitled:corpus', source)!
		report := client.pull('untitled:corpus', none)!
		model := DiagnosticModel{source, .utf16}
		model.verify(report) or { return error('${path}: ${err}') }
		items := report.items or { return error('expected diagnostics') }
		count += items.len
		println('file\t${path}\t${source.len}\t${items.len}')
	}
	println('files=${paths.len}; diagnostics=${count}')
}

enum FileMetric {
	diagnostics
	grammar
	symbols
	functions
	ranges
	folds
	items
	definitions
	roots
	bindings
	contexts
	links
	names
	signatures
}

fn (metric FileMetric) run(paths Corpus) ! {
	if metric == .diagnostics { return paths.diagnostics() }
	if metric == .grammar { return paths.grammar() }
	mut buffer := ParseBuffer{}
	mut total, mut extra := 0, 0
	paired := metric in [.roots, .signatures, .contexts]
	for path in paths {
		count, other := metric.inspect(path, mut buffer)!
		total += count
		extra += other
		prefix := 'file\t${path}'
		plain := metric == .definitions
		row := if plain { prefix } else { '${prefix}\t${count}' }
		println(if paired { '${row}\t${other}' } else { row })
	}
	label := if metric == .bindings { 'names' } else { metric.str() }
	result := 'files=${paths.len}; ${label}=${total}'
	key := if metric == .contexts { 'rejected' } else { 'nodes' }
	println(if paired { '${result}; ${key}=${extra}' } else { result })
}

fn (m FileMetric) inspect(path string, mut buffer ParseBuffer) !(int, int) {
	source := os.read_file(path)!
	if m == .links { return DefinitionSample.inspect(source)!, 0 }
	if m == .contexts { return Campaign.inspect_type_contexts(source) }
	parsed := buffer.source(source, .file)!
	tree := parsed.tree
	if m == .roots { return TypeModel.tree(tree) }
	if m == .signatures { return TypeModel.signatures(tree) }
	if m == .functions { return AstModel{tree}.verify(), 0 }
	if m == .items {
		surface := Surface.lower(tree)
		model := ItemModel{tree}
		model.verify(surface)
		model.identities(surface)!
		return surface.items.len, 0
	}
	if m in [.names, .bindings, .definitions] {
		return m.resolve(tree, path)!, 0
	}
	snapshot := Snapshot.new(source)!
	doc := DocumentCheck{File.from(snapshot, parsed)!}
	if m == .ranges { return doc.selections()!, 0 }
	if m == .folds {
		folds := doc.folds()!
		assert doc.File.folds()! == folds
		return folds.len, 0
	}
	outline := buffer.source(source, .declarations)!
	revision := Revision{parsed, Surface.lower(tree)}
	rows := revision.symbols(outline)!
	doc.validate_symbols(rows)!
	assert Outline.read(tree)!.items == rows
	return rows.len, 0
}

fn (m FileMetric) resolve(tree &Tree, path string) !int {
	id := FileId(1)
	mut registry := Registry{ file: id }
	index := registry.revise(tree)
	if m == .names {
		region := index.lower(tree.root())!
		return TypeSourceModel{tree}.verify(region)
	}
	input := Module[&hir.Index]{path, [index]}
	world := World.new([input], none)!
	if m == .definitions {
		model := ResolveModel{index, world, tree.source}
		return model.verify() or { return error(path) }
	}
	sources := {
		id: tree.source
	}
	model := TypeBindingModel{world, sources}
	region := index.lower(tree.root())!
	return model.verify(region) or { return error(path) }
}

const corpus_checks = {
	'--diagnostic-corpus':   FileMetric.diagnostics
	'--grammar-corpus':      FileMetric.grammar
	'--symbol-corpus':       FileMetric.symbols
	'--ast-corpus':          FileMetric.functions
	'--selection-corpus':    FileMetric.ranges
	'--folding-corpus':      FileMetric.folds
	'--item-corpus':         FileMetric.items
	'--resolve-corpus':      FileMetric.definitions
	'--type-corpus':         FileMetric.roots
	'--type-binding-corpus': FileMetric.bindings
	'--type-context-corpus': FileMetric.contexts
	'--project-corpus':      FileMetric.links
	'--type-source-corpus':  FileMetric.names
	'--signature-corpus':    FileMetric.signatures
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
