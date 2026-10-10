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
		lowering.advance(mut scopes)
	}
	return Surface{
		items:   lowering.items
		origins: lowering.origins
		imports: lowering.imports
		types:   lowering.types
		methods: lowering.methods
	}
}

fn (mut l Lowering) advance(mut scopes []Scope) {
	last := scopes.len - 1
	node := scopes[last].walk.next() or {
		scopes.delete_last()
		return
	}
	scope := scopes[last]
	next := l.collect(node, scope.parent, scope.docs)
	scopes[last].documentation(node)
	scopes << next or { return }
}

fn (mut l Lowering) collect(node Element, parent int, docs Span) ?Scope {
	if node.kind in [.token, .block, .function_expression] {
		return none
	}
	if node.kind !in item_kinds {
		return Scope{ parent: parent, walk: node.children() }
	}
	names, spans := Lowering.names(node)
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

fn Lowering.names(node Element) ([]string, []Span) {
	mut names := []string{}
	mut spans := []Span{}
	if method := StaticMethod.cast(node) {
		names << method.name.text()
		spans << Span{method.name.start, method.name.end}
		return names, spans
	}
	if embedded := EmbeddedType.cast(node) {
		name := embedded.name
		names << name.text()
		spans << Span{name.start, name.end}
		return names, spans
	}
	for name in Children.new[Name](node) {
		names << name.text()
		spans << Span{name.start, name.end}
	}
	return names, spans
}

fn (mut s Scope) documentation(node Element) {
	if node.kind == .token {
		s.comment(node)
		return
	}
	s.docs = Span{}
	mut trailing := node.trivia()
	for trivia in trailing {
		s.comment(trivia)
	}
}

fn (mut s Scope) comment(node Element) {
	keep := match node.token {
		.whitespace { s.docs.end == 0 || Scope.line_breaks(node) < 2 }
		.line_comment { Scope.starts_line(node) }
		else { false }
	}
	if !keep {
		s.docs = Span{}
		return
	}
	if node.token == .line_comment {
		docs := s.docs
		start := if docs.end > 0 { docs.start } else { node.start }
		s.docs = Span{start, node.end}
	}
}

fn Scope.line_breaks(node Element) int {
	mut count := 0
	for offset in node.start .. node.end {
		count += int(node.tree.source[offset] == `\n`)
	}
	return count
}

fn Scope.starts_line(node Element) bool {
	for offset := node.start - 1; offset >= 0; offset-- {
		byte := node.tree.source[offset]
		if byte == `\n` { return true }
		if byte !in [` `, `\t`, `\r`] { return false }
	}
	return true
}
