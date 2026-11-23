module ast

import modules.syntax { Element, Walk }
import strings
import modules.sequence { deduplicate }

@[heap; noinit]
pub struct ImportSummary {
pub:
	paths []string
}

pub fn ImportSummary.read(root Element) &ImportSummary {
	mut paths := []string{}
	for path in Imports.from(root) {
		paths << path.name
	}
	if paths.len == 0 { return no_imports }
	paths.sort()
	deduplicate(mut paths)
	return &ImportSummary{paths}
}

pub const no_imports = &ImportSummary{[]string{}}

@[noinit]
pub struct Imports {
mut:
	walk Walk
}

pub fn Imports.from(root Element) Imports {
	return Imports{root.walk()}
}

pub fn (mut imports Imports) next() ?ImportPath {
	for {
		node := imports.walk.next()?
		if node.kind in [.root, .comptime_if, .comptime_block] { continue }
		imports.walk.skip_children(node)
		if node.kind != .import_declaration { continue }
		spec := node.lookup(.import_spec) or { continue }
		path := ImportPath.read(spec) or { continue }
		return path
	}
	return none
}

@[noinit]
pub struct ImportPath {
pub:
	name  string
	start int
	end   int
}

pub fn ImportPath.read(spec Element) ?ImportPath {
	if spec.kind != .import_spec || spec.lookup(.missing) != none {
		return none
	}
	mut bytes := strings.new_builder(32)
	mut expect_name := true
	mut end := spec.start
	mut tokens := spec.children()
	for {
		token := tokens.token() or { break }
		word := token.token.is_word()
		allowed := if expect_name { word } else { token.token == .dot }
		if !allowed { return none }
		spelling := token.borrowed_text()
		if spelling[0] == `@` { return none }
		bytes.write_string(spelling)
		end = token.end
		expect_name = !expect_name
	}
	if expect_name {
		return none
	}
	return ImportPath{bytes.str(), spec.start, end}
}
