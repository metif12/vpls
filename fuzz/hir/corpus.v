module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.hir { Surface }
import modules.testkit.semantic { ItemModel }
import os

fn Campaign.item_corpus(directory string) ! {
	mut paths := os.walk_ext(directory, '.v')
	paths << os.walk_ext(directory, '.vsh')
	paths.sort()
	if paths.len == 0 {
		return error('corpus contains no V sources')
	}
	mut total := 0
	for path in paths {
		file := Parse.file(Lexed.new(os.read_file(path)!))!
		surface := Surface.lower(file.tree)
		model := ItemModel{file.tree}
		model.verify(surface)
		model.identities(surface)!
		total += surface.items.len
		println('file\t${path}\t${surface.items.len}')
	}
	println('files=${paths.len}; items=${total}')
}
