module main

import modules.analysis { File }
import modules.testkit.protocol { SelectionModel }
import modules.testkit.text as textkit { TextModel }
import modules.text { Snapshot }
import os

fn Campaign.selection_corpus(directory string) ! {
	mut paths := os.walk_ext(directory, '.v')
	paths << os.walk_ext(directory, '.vsh')
	paths.sort()
	if paths.len == 0 {
		return error('corpus contains no V sources')
	}
	mut total := 0
	for path in paths {
		file := File.new(Snapshot.new(os.read_file(path)!)!)!
		scalars := TextModel{file.text.content}
		boundaries := scalars.boundaries(.utf8)
		mut offsets := [file.text.content.len, 0]
		for part in 1 .. 8 {
			offsets << boundaries[(boundaries.len - 1) * part / 8].offset
		}
		model := SelectionModel{file.syntax.tree}
		selected := file.selections(offsets)!
		model.verify(offsets, selected)
		for range in selected.ranges {
			file.text.position(range.start, .utf16)!
			file.text.position(range.end, .utf16)!
		}
		total += selected.ranges.len
		println('file\t${path}\t${selected.ranges.len}')
	}
	println('files=${paths.len}; ranges=${total}')
}
