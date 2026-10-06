module hir

import modules.ast { Children, EmbeddedType, Name, StaticMethod }
import modules.syntax { Element, Tree, Walk }

struct Scope {
	parent int
mut:
	walk Walk
	docs Span
}

struct Lowering {
mut:
	items   []Item
	origins []Origin
	imports map[int]Import
	types   map[int]TypeHint
	methods map[int]MethodHint
}

pub fn Surface.lower(tree &Tree) Surface {
	mut lowering := Lowering{}
	root := Scope{ parent: -1, walk: tree.root().children() }
	mut scopes := [root]
	for scopes.len > 0 {
		mut scope := scopes.pop()
		node := scope.walk.next() or { continue }
		next := lowering.collect(node, scope.parent, scope.docs)
		scope.documentation(node)
		scopes << scope
		scopes << next or { continue }
	}
	return Surface{
		items:   lowering.items
		origins: lowering.origins
		imports: lowering.imports
		types:   lowering.types
		methods: lowering.methods
	}
}

fn (mut l Lowering) collect(node Element, parent int, docs Span) ?Scope {
	if node.kind in [.token, .block, .function_expression] {
		return none
	}
	if node.kind !in item_kinds {
		return Scope{ parent: parent, walk: node.children() }
	}
	mut names := []string{}
	mut spans := []Span{}
	if method := StaticMethod.cast(node) {
		names << method.name.text()
		spans << Span{method.name.start, method.name.end}
	} else if embedded := EmbeddedType.cast(node) {
		name := embedded.name
		names << name.text()
		spans << Span{name.start, name.end}
	} else {
		for name in Children.new[Name](node) {
			names << name.text()
			spans << Span{name.start, name.end}
		}
	}
	parameters, positions := TypeParameters.lower(node)
	origin := Origin{
		range:         Span{node.start, node.end}
		names:         spans
		signature:     Span.signature(node)
		documentation: docs
		parameters:    positions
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
	next := Scope{ parent: l.items.len, walk: node.children() }
	if imported := Import.lower(node) {
		l.imports[l.items.len] = imported
	}
	if typ := TypeHint.lower(node) {
		l.types[l.items.len] = typ
	}
	if method := MethodHint.lower(node) {
		l.methods[l.items.len] = method
	}
	l.items << Item{ ...item }
	l.origins << Origin{ ...origin }
	return next
}
