module main

import modules.analysis { File }
import modules.testkit.protocol { FoldingModel }
import modules.text { Snapshot }
import os

fn Campaign.folding_corpus(directory string) ! {
	mut paths := os.walk_ext(directory, '.v')
	paths << os.walk_ext(directory, '.vsh')
	paths.sort()
	if paths.len == 0 {
		return error('corpus contains no V sources')
	}
	mut total := 0
	for path in paths {
		total += Campaign.inspect_folding_file(path)!
	}
	println('files=${paths.len}; folds=${total}')
}

fn Campaign.inspect_folding_file(path string) !int {
	file := File.new(Snapshot.new(os.read_file(path)!)!)!
	folds := file.folds()!
	model := FoldingModel{ source: file.text.content }
	model.verify(folds)
	for fold in folds {
		file.text.position(fold.start, .utf16)!
		file.text.position(fold.end, .utf16)!
	}
	assert file.folds()! == folds
	println('file\t${path}\t${folds.len}')
	return folds.len
}
