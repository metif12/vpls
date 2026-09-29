module ast

import modules.syntax { Element }
import strings

@[noinit]
pub struct ImportPath {
pub:
	text string @[required]
}

pub fn ImportPath.read(spec Element) ?ImportPath {
	if spec.kind != .import_spec || spec.lookup(.missing) != none {
		return none
	}
	mut bytes := strings.new_builder(32)
	mut expect_name := true
	mut valid := true
	mut tokens := spec.children()
	for valid {
		token := tokens.token() or { break }
		word := token.token == .identifier || token.token.is_keyword()
		allowed := if expect_name { word } else { token.token == .dot }
		valid = allowed && token.tree.source[token.start] != `@`
		token.write_to(mut bytes)
		expect_name = !expect_name
	}
	if !valid || expect_name {
		return none
	}
	return ImportPath{bytes.str()}
}
