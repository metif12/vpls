module ast

import modules.syntax { Element }
import strings
import modules.sequence { deduplicate }

@[heap; noinit]
pub struct ImportSummary {
pub:
	paths []string
}

pub fn ImportSummary.read(root Element) &ImportSummary {
	mut paths := []string{}
	mut walk := root.walk()
	for {
		node := walk.next() or { break }
		if node.kind in [.root, .comptime_if, .comptime_block] {
			continue
		}
		walk.skip_children(node)
		if node.kind != .import_declaration {
			continue
		}
		spec := node.lookup(.import_spec) or { continue }
		path := ImportPath.read(spec) or { continue }
		paths << string(path)
	}
	if paths.len == 0 { return no_imports }
	paths.sort()
	deduplicate(mut paths)
	return &ImportSummary{paths}
}

pub const no_imports = &ImportSummary{[]string{}}

pub type ImportPath = string

pub fn ImportPath.read(spec Element) ?ImportPath {
	if spec.kind != .import_spec || spec.lookup(.missing) != none {
		return none
	}
	mut bytes := strings.new_builder(32)
	mut expect_name := true
	mut tokens := spec.children()
	for {
		token := tokens.token() or { break }
		word := token.token.is_word()
		allowed := if expect_name { word } else { token.token == .dot }
		if !allowed { return none }
		spelling := token.borrowed_text()
		if spelling[0] == `@` { return none }
		bytes.write_string(spelling)
		expect_name = !expect_name
	}
	if expect_name {
		return none
	}
	return ImportPath(bytes.str())
}
