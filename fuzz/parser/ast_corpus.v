module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.testkit.astmodel { Model }
import os

fn Campaign.ast_corpus(directory string) ! {
	mut paths := os.walk_ext(directory, '.v')
	paths << os.walk_ext(directory, '.vsh')
	paths.sort()
	if paths.len == 0 {
		return error('corpus contains no V sources')
	}
	mut total := 0
	for path in paths {
		parsed := Parse.file(Lexed.new(os.read_file(path)!))!
		model := Model{parsed.tree}
		count := model.verify()
		total += count
		println('file\t${path}\t${count}')
	}
	println('files=${paths.len}; functions=${total}')
}
