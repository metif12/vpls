module parser

import modules.testkit.syntax { SyntaxResult, Shape }

fn test_import_and_module_headers_accept_keyword_module_names() {
	source := 'module type\nimport type\nimport pkg.type\nimport type.bar'
	parsed := SyntaxResult.accepted.parse(source, .file)!
	shape := Shape.new(parsed.tree, [.module_declaration, .import_spec])
	assert shape.texts[.module_declaration] == ['module type']
	expected := ['type', 'pkg.type', 'type.bar']
	assert shape.texts[.import_spec] == expected
}

fn test_unfinished_module_paths_preserve_following_declarations() {
	for prefix in ['import net.', 'import', 'module'] {
		source := prefix + '\nfn following() {}'
		parsed := SyntaxResult.rejected.parse(source, .file)!
		shape := Shape.new(parsed.tree, [.function_declaration])
		assert shape.texts[.function_declaration] == ['fn following() {}']
	}
}

fn test_module_names_reject_identifier_escapes() {
	invalid := ['module @type', 'import @os', 'import pkg.@type']
	SyntaxResult.rejected.check(invalid, .file)!
}
