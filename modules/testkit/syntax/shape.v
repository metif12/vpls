module syntax

import modules.syntax { Kind, Tree }

pub struct Shape {
pub:
	kinds []Kind
	texts map[Kind][]string
}

pub fn Shape.new(tree &Tree, text_kinds []Kind) Shape {
	mut kinds := []Kind{}
	mut texts := map[Kind][]string{}
	mut walk := tree.walk()
	for {
		element := walk.node() or { break }
		if element.kind == .root { continue }
		kinds << element.kind
		if element.kind !in text_kinds { continue }
		texts[element.kind] << element.borrowed_text().trim_space()
	}
	return Shape{kinds, texts}
}

pub fn Shape.verify_counts(tree &Tree, mut expected map[Kind]int) {
	mut walk := tree.walk()
	for {
		node := walk.node() or { break }
		if node.kind in expected { expected[node.kind]-- }
	}
	for kind, difference in expected {
		assert difference == 0, '${kind}: ${tree.source}'
	}
}

pub fn Shape.same(actual &Tree, expected &Tree) bool {
	if actual.source != expected.source { return false }
	mut right := expected.walk()
	for left in actual.walk() {
		other := right.next() or { return false }
		if left.kind != other.kind || left.token != other.token {
			return false
		}
		if left.start != other.start || left.end != other.end {
			return false
		}
		mut left_count, mut right_count := 0, 0
		for _ in left.children() { left_count++ }
		for _ in other.children() { right_count++ }
		if left_count != right_count { return false }
	}
	return right.next() == none
}
