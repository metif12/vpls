module hir

import modules.lexer { Identifier }
import modules.syntax { Element }
import modules.ast { ImportPath }

pub struct Import {
pub:
	path     string
	alias    string
	symbols  []string
	complete bool = true
}

fn Import.lower(node Element) ?Import {
	if node.kind != .import_declaration {
		return none
	}
	if node.lookup(.missing) != none {
		return none
	}
	spec := node.lookup(.import_spec)?
	path := ImportPath.read(spec)?
	text := path.text
	alias := if named := spec.lookup(.import_alias) {
		Import.alias(named)?
	} else {
		text.all_after_last('.')
	}
	symbols := if selected := spec.lookup(.import_symbols) {
		Import.symbols(selected)
	} else {
		[]string{}
	}
	return Import{text, alias, symbols, Import.complete(spec)}
}

fn Import.alias(node Element) ?string {
	mut tokens := node.children()
	for token in tokens {
		name := Import.name(token, false) or { continue }
		return name
	}
	return none
}

fn Import.symbols(node Element) []string {
	mut symbols := []string{}
	mut tokens := node.children()
	for token in tokens {
		symbols << Import.name(token, true) or { continue }
	}
	return symbols
}

fn Import.name(token Element, keywords bool) ?string {
	if token.kind != .token {
		return none
	}
	word := token.token == .identifier || (keywords && token.token.is_keyword())
	if !word {
		return none
	}
	return Identifier.unescape(token.text())
}

fn Import.complete(node Element) bool {
	mut walk := node.walk()
	mut complete := true
	for complete {
		child := walk.next() or { break }
		complete = Import.valid(child)
	}
	return complete
}

fn Import.valid(node Element) bool {
	word := node.token == .identifier || node.token.is_keyword()
	punctuation := node.token in [.dot, .left_brace, .right_brace, .comma]
	return match node.kind {
		.missing, .error { false }
		.token { word || punctuation || node.token.is_trivia() }
		else { true }
	}
}
