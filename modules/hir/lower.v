module hir

import modules.ast { Children, Name }
import modules.syntax { Element, Tree, Walk }

struct Scope {
	parent int
mut:
	walk Walk
}

struct Lowering {
mut:
	items   []Item
	origins []Origin
	imports map[int]Import
	types   map[int]NominalType
}

pub fn Surface.lower(tree &Tree) Surface {
	mut lowering := Lowering{}
	mut scopes := [Scope{-1, tree.root().children()}]
	for scopes.len > 0 {
		mut scope := scopes.pop()
		node := scope.walk.next() or { continue }
		scopes << scope
		next := lowering.collect(node, scope.parent) or { continue }
		scopes << next
	}
	return Surface{
		items:   lowering.items
		origins: lowering.origins
		imports: lowering.imports
		types:   lowering.types
	}
}

fn (mut l Lowering) collect(node Element, parent int) ?Scope {
	if node.kind in [.token, .block, .function_expression] {
		return none
	}
	if node.kind !in item_kinds {
		return Scope{parent, node.children()}
	}
	mut names := []string{}
	mut spans := []Span{}
	mut declared := Children.new[Name](node)
	for name in declared {
		names << name.text()
		spans << Span{name.start, name.end}
	}
	body := if block := node.lookup(.block) {
		Span{block.start, block.end}
	} else {
		none
	}
	parameters, positions := TypeParameters.lower(node)
	origin := Origin{
		range:      Span{node.start, node.end}
		names:      spans
		body:       body
		parameters: positions
	}
	item := Item{
		kind:       node.kind
		names:      names
		receiver:   Signature.receiver(node)
		parent:     parent
		signature:  Signature.encode(node, true)
		modifiers:  Modifiers.read(node)
		parameters: parameters
	}
	next := Scope{l.items.len, node.children()}
	if imported := Import.lower(node) {
		l.imports[l.items.len] = imported
	}
	if typ := NominalType.lower(node) {
		l.types[l.items.len] = typ
	}
	l.items << Item{ ...item }
	l.origins << Origin{ ...origin }
	return next
}
