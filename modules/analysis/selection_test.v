module analysis

import modules.text { Snapshot }

fn test_selection_ranges_share_ancestors_and_keep_request_order() {
	file := File.parse(Snapshot.new('fn f(){foo+bar}')!, .file)!
	selected := file.selections([11, 8, 11, 3])!
	expected := [
		Selection{0, 15, none},
		Selection{3, 4, 0},
		Selection{6, 15, 0},
		Selection{7, 14, 2},
		Selection{7, 10, 3},
		Selection{11, 14, 3},
	]
	assert selected.ranges == expected
	assert selected.leaves == [5, 4, 5, 1]
	assert file.selections([]int{})! == Selections{}
}

fn test_selection_boundary_bias_whitespace_comments_and_empty_source() {
	file := File.parse(Snapshot.new('a+b')!, .file)!
	selected := file.selections([0, 1, 2, 3])!
	assert selected.leaves == [1, 2, 3, 3]
	assert selected.ranges[1] == Selection{0, 1, 0}
	assert selected.ranges[2] == Selection{1, 2, 0}
	assert selected.ranges[3] == Selection{2, 3, 0}
	space := File.parse(Snapshot.new(' \r\n ')!, .file)!
	assert space.selections([0, 4])!.ranges == [Selection{0, 4, none}]
	empty := File.parse(Snapshot.new('')!, .file)!
	assert empty.selections([0, 0])!.leaves == [0, 0]
	assert empty.selections([0])!.ranges == [Selection{0, 0, none}]
	comment := File.parse(Snapshot.new('/*中😀*/\n')!, .file)!
	comments := comment.selections([3])!
	leaf := comments.ranges[comments.leaves[0]]
	assert leaf == Selection{0, 11, 0}
}

fn test_selection_offsets_are_validated_before_traversal() {
	file := File.parse(Snapshot.new('fn f() {}')!, .file)!
	for offset in [-1, 10] {
		mut message := ''
		file.selections([0, offset]) or { message = err.msg() }
		assert message == 'selection offset outside text'
	}
}

fn test_deep_selection_paths_use_a_shared_iterative_chain() {
	depth := 10000
	source := 'fn f(){' + '('.repeat(depth) + 'x' + ')'.repeat(depth) + '}'
	file := File.parse(Snapshot.new(source)!, .file)!
	assert file.syntax.diagnostics.len == 0
	selected := file.selections([depth + 7, depth + 7])!
	assert selected.leaves[0] == selected.leaves[1]
	assert selected.ranges.len == depth + 3
	assert selected.ranges[0].parent == none
	for index in 1 .. selected.ranges.len {
		assert selected.ranges[index].parent? == index - 1
	}
}
