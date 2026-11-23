module analysis

import modules.testkit.semantic
import modules.text { Snapshot }

fn test_folds_preserve_delimiters_and_group_adjacent_headers() {
	source := 'import os\nimport math\n\n// first\n// second\n\n' +
		'fn f(){\n consume(\n  value\n )\n}\n'
	file := semantic.file(.file, Snapshot.new(source)!)!
	assert file.syntax.diagnostics.len == 0
	folds := file.folds()!
	expected := [
		'\nimport math',
		'\n// second',
		'\n consume(\n  value\n )\n',
		'\n  value\n ',
	]
	assert folds.map(source[it.start..it.end]) == expected
	kinds := [FoldingKind.imports, .comment, .region, .region]
	assert folds.map(it.kind) == kinds
}

fn test_grouping_respects_blank_lines_comments_and_conditional_branches() {
	source := 'import os\nimport math\n\nimport time\n' +
		'import strings // separated\nimport arrays\n' +
		'// one\n// two\n\n// three\n' +
		'\$if linux {\nimport a\n} \$else {\nimport b\n}'
	for newline in ['\n', '\r', '\r\n'] {
		snapshot := Snapshot.new(source.replace('\n', newline))!
		file := semantic.file(.file, snapshot)!
		folds := file.folds()!
		imports := folds.filter(it.kind == .imports)
		assert imports.len == 2
		assert folds.filter(it.kind == .comment).len == 1
		last := imports.last()
		fragment := file.text.content[last.start..last.end]
		assert fragment == newline + 'import strings'
	}
}

fn test_unclosed_regions_do_not_claim_later_declarations() {
	sources := [
		'fn broken(\n x int\nfn good(){\n ok()\n}',
		'fn broken(){\n fail()\nfn good(){\n ok()\n}',
	]
	for source in sources {
		file := semantic.file(.file, Snapshot.new(source)!)!
		assert file.syntax.diagnostics.len > 0
		folds := file.folds()!
		assert folds.len == 1
		assert source[folds[0].start..folds[0].end] == '\n ok()\n'
	}
}

fn test_sql_asm_strings_and_comments_keep_distinct_boundaries() {
	source := 'fn f(){\n sql db {\nselect from Item\n}\n' +
		'asm amd64 {\nmov rax, rbx\n}\n' +
		"a := '{\ntext\n}'\nb := r'raw\ntext'\n/* one\ntwo */\n}"
	file := semantic.file(.file, Snapshot.new(source)!)!
	assert file.syntax.diagnostics.len == 0
	folds := file.folds()!
	assert folds.len == 6
	assert source[folds[1].start..folds[1].end] == '\nselect from Item\n'
	assert source[folds[2].start..folds[2].end] == '\nmov rax, rbx\n'
	assert source[folds[3].start..folds[3].end] == '{\ntext\n}'
	assert source[folds[4].start..folds[4].end] == 'raw\ntext'
	assert source[folds[5].start..folds[5].end] == ' one\ntwo */'
}

fn test_deep_folds_are_iterative_and_subtree_walks_keep_offsets() {
	depth := 10000
	source := 'fn f(){\n' + '(\n'.repeat(depth) + 'x' +
		'\n)'.repeat(depth) + '\n}\nfn tail(){}'
	file := semantic.file(.file, Snapshot.new(source)!)!
	assert file.syntax.diagnostics.len == 0
	folds := file.folds()!
	assert folds.len == depth + 1
	assert folds[0].start == 7
	assert folds.last().end - folds.last().start == 3
	mut root := file.syntax.tree.root().children()
	declaration := root.seek(.function_declaration)?
	body := declaration.lookup(.block)?
	mut walk := body.walk()
	assert walk.next()?.start == 6
	mut length := 0
	for node in walk {
		assert node.start >= body.start && node.end <= body.end
		length += if node.kind == .token { node.end - node.start } else { 0 }
	}
	assert length == body.end - body.start
}
