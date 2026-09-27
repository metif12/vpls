module hir

import modules.syntax { Element }
import strings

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
	mut path := ImportPath{ bytes: strings.new_builder(32) }
	mut tokens := spec.children()
	for token in tokens {
		path.read(token)?
	}
	if path.expect_name {
		return none
	}
	text := path.bytes.str()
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

struct ImportPath {
mut:
	bytes       strings.Builder
	expect_name bool = true
}

fn (mut p ImportPath) read(token Element) ? {
	if token.kind != .token || token.token.is_trivia() {
		return
	}
	word := token.token == .identifier || token.token.is_keyword()
	valid := if p.expect_name { word } else { token.token == .dot }
	if !valid || token.tree.source[token.start] == `@` {
		return none
	}
	for offset in token.start .. token.end {
		p.bytes.write_u8(token.tree.source[offset])
	}
	p.expect_name = !p.expect_name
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
	return token.text().trim_string_left('@')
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
