module main

import modules.resolve { ModuleInput, World }
import modules.testkit.semantic { ResolveModel }
import os

fn Campaign.resolve_corpus(directory string) ! {
	mut paths := os.walk_ext(directory, '.v')
	paths << os.walk_ext(directory, '.vsh')
	paths.sort()
	if paths.len == 0 {
		return error('corpus contains no V sources')
	}
	mut count := 0
	for path in paths {
		source := os.read_file(path)!
		index := Campaign.resolve_index(0, source)!
		input := ModuleInput{path, [index]}
		world := World.new([input])!
		model := ResolveModel{index, world, source}
		count += model.verify() or { return error(@FN) }
		println('file\t${path}')
	}
	println('files=${paths.len}; definitions=${count}')
}
