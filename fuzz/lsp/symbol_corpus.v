module main

import modules.analysis { File }
import modules.text { Snapshot }
import os

fn Campaign.symbol_corpus(directory string) ! {
	mut paths := os.walk_ext(directory, '.v')
	paths << os.walk_ext(directory, '.vsh')
	paths.sort()
	if paths.len == 0 {
		return error('corpus contains no V sources')
	}
	mut total := 0
	for path in paths {
		total += Campaign.inspect_symbol_file(path)!
	}
	println('files=${paths.len}; symbols=${total}')
}

fn Campaign.inspect_symbol_file(path string) !int {
	snapshot := Snapshot.new(os.read_file(path)!)!
	file := File.new(snapshot)!
	symbols := file.symbols()
	mut previous := 0
	for index, symbol in symbols {
		assert symbol.name.len > 0
		assert symbol.selection_start >= previous
		assert symbol.start <= symbol.selection_start
		assert symbol.selection_start < symbol.selection_end
		assert symbol.selection_end <= symbol.end
		assert symbol.end <= snapshot.content.len
		assert symbol.parent >= -1 && symbol.parent < index
		snapshot.position(symbol.start, .utf16)!
		snapshot.position(symbol.end, .utf16)!
		snapshot.position(symbol.selection_start, .utf16)!
		snapshot.position(symbol.selection_end, .utf16)!
		previous = symbol.selection_end
		parent := symbol.parent
		assert parent < 0 || symbols[parent].start <= symbol.start
		assert parent < 0 || symbol.end <= symbols[parent].end
	}
	assert file.symbols() == symbols
	println('file\t${path}\t${symbols.len}')
	return symbols.len
}
