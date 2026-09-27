module parser

import modules.lexer { Lexed }
import modules.testkit.syntaxshape { Shape }

fn test_import_and_module_headers_accept_keyword_module_names() {
	source := 'module type\nimport type\nimport pkg.type\nimport type.bar'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.module_declaration, .import_spec])
	assert shape.texts[.module_declaration] == ['module type']
	expected := ['type', 'pkg.type', 'type.bar']
	assert shape.texts[.import_spec] == expected
}

fn test_unfinished_module_paths_preserve_following_declarations() {
	for prefix in ['import net.', 'import', 'module'] {
		source := prefix + '\nfn following() {}'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0
		shape := Shape.new(parsed.tree, [.function_declaration])
		assert shape.texts[.function_declaration] == ['fn following() {}']
	}
}

fn test_module_names_reject_identifier_escapes() {
	for source in ['module @type', 'import @os', 'import pkg.@type'] {
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, source
	}
}
