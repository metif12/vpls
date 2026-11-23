module main

import modules.project { Module }
import modules.hir { Registry, Surface }
import modules.parser { EntryPoint }
import modules.resolve { World }
import modules.testkit.semantic { ItemModel, TypeBindingModel }
import modules.vfs { FileId }
import os
import rand

fn Campaign.type_contexts() ! {
	mut names := []string{}
	for slot in 0 .. rand.intn(12)! + 1 {
		names << 'T${slot}'
	}
	if rand.intn(2)! == 0 {
		names << '@map'
	}
	mut spellings := names.clone()
	escaped := rand.intn(names.len)!
	spellings[escaped] = '@' + spellings[escaped].trim_string_left('@')
	parameters := spellings.join(', ')
	fields := names.map('value_' + it.trim_string_left('@') + ' ' + it)
	source := 'interface Owner[${parameters}] { ' +
		'convert[T0, Local](' + fields.join(',') + ', number int) Local }'
	parsed := EntryPoint.file.source(source)!
	mut registry := Registry{ file: FileId(1) }
	semantics := registry.source(parsed.tree)!
	index := semantics.index
	world := World.new([Module[&hir.Index]{'input', [index]}], none)!
	bound := world.bind_source(semantics)!
	owner := index.id(index.surface.items.len - 1)
	for name in names {
		anchor := 'value_' + name.trim_string_left('@') + ' '
		point := source.index(anchor) or { return error('missing parameter') }
		link := bound.definition_at(point + anchor.len) or {
			return error('missing type')
		}
		assert link.target.symbol.kind == .parameter
		assert (link.target.symbol.owner == owner) == (name == 'T0')
	}
	sources := {
		FileId(1): source
	}
	model := TypeBindingModel{world, sources}
	assert (model.verify(semantics) or { return error(@FN) }) == names.len + 2
	accepted, rejected := model.contexts(index) or { return error(@FN) }
	assert accepted == index.surface.items.len && rejected == 0
	mutated := Campaign.mutate(source)!
	Campaign.inspect_type_contexts(mutated)!
}

fn Campaign.inspect_type_contexts(source string) !(int, int) {
	parsed := EntryPoint.file.source(source)!
	model := ItemModel{parsed.tree}
	surface := Surface.lower(parsed.tree)
	model.verify(surface)
	index := model.identities(surface)!
	world := World.new([Module[&hir.Index]{'input', [index]}], none)!
	bindings := TypeBindingModel{world, {
		index.file: source
	}}
	return bindings.contexts(index) or { return error(@FN) }
}

fn (paths Corpus) type_contexts() ! {
	mut accepted := 0
	mut rejected := 0
	for path in paths {
		source := os.read_file(path)!
		valid, invalid := Campaign.inspect_type_contexts(source)!
		accepted += valid
		rejected += invalid
		println('file\t${path}\t${valid}\t${invalid}')
	}
	println('files=${paths.len}; contexts=${accepted}; rejected=${rejected}')
}
