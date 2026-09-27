module hir

import modules.ast { Children, Name }
import modules.syntax { Element, Tree, Walk }

struct Scope {
	parent int
mut:
	walk Walk
}

pub fn Surface.lower(tree &Tree) Surface {
	mut items := []Item{}
	mut origins := []Origin{}
	mut scopes := [Scope{-1, tree.root().children()}]
	for scopes.len > 0 {
		mut scope := scopes.pop()
		node := scope.walk.next() or { continue }
		scopes << scope
		next := scope.lower(node, mut items, mut origins) or { continue }
		scopes << next
	}
	return Surface{items, origins}
}

fn (scope Scope) lower(node Element, mut items []Item,
	mut origins []Origin) ?Scope {
	if node.kind in [.token, .block, .function_expression] {
		return none
	}
	if node.kind !in item_kinds {
		return Scope{scope.parent, node.children()}
	}
	mut names := []string{}
	mut spans := []Span{}
	mut declared := Children.new[Name](node)
	for name in declared {
		names << name.text()
		spans << Span{name.start, name.end}
	}
	body := node.lookup(.block)
	origin := Origin{
		range: Span{node.start, node.end}
		names: spans
		body:  if block := body { Span{block.start, block.end} } else { none }
	}
	item := Item{
		kind:      node.kind
		names:     names
		receiver:  Signature.receiver(node)
		parent:    scope.parent
		signature: Signature.encode(node, true)
	}
	next := Scope{items.len, node.children()}
	items << Item{ ...item }
	origins << Origin{ ...origin }
	return next
}
