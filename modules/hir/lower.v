module hir

import modules.ast { DeclarationKind, Name, StaticMethod }
import modules.syntax { Element, Kind, Walk }

enum SurfaceNode {
	pruned
	container
	section
	item
}

fn SurfaceNode.of(kind Kind) SurfaceNode {
	match kind {
		.block, .unparsed_body, .function_expression { return .pruned }
		.name, .declaration_name, .literal, .named_type, .qualified_type {
			return .pruned
		}
		.member_section { return .section }
		.import_declaration, .embedded_type, .comptime_for { return .item }
		else {}
	}
	return if DeclarationKind.from(kind) != none { .item } else { .container }
}

const public_member_owners = [
	Kind.enum_declaration,
	.interface_declaration,
	.sum_declaration,
]!

struct Scope {
	parent int
mut:
	flags Modifiers
	walk  Walk
}

struct Lowering {
	previous ?&Surface
	start    int
mut:
	templates TypeTemplates
	scopes    []Scope
	items     []Item
	origins   []Origin
	spans     []Span
	labels    []string
}

fn (mut l Lowering) walk(root Scope) {
	l.scopes << root
	for l.scopes.len > 0 {
		last := l.scopes.len - 1
		node := l.scopes[last].walk.node() or {
			l.scopes.delete_last()
			continue
		}
		next := l.collect(node, mut l.scopes[last])
		l.scopes << next or { continue }
	}
}

fn (mut l Lowering) finish() Surface {
	if previous := l.previous {
		if l.items == previous.items[l.start..] {
			return Surface{previous.SharedDeclarations, l.locations()}
		}
		mut items := []Item{cap: l.start + l.items.len}
		items << previous.items[..l.start]
		items << l.items
		l.items = items
	}
	mut imports := []&Import{}
	mut complete := true
	mut names := 0
	mut total := 0
	for item in l.items {
		total += item.names.len
		flags := item.modifiers
		if flags.has(.scoped) || flags.has(.method) { continue }
		names += item.names.len
		if item.kind != .import_declaration { continue }
		imported := item.imported or {
			complete = false
			continue
		}
		imports << imported
		complete = complete && imported.complete
	}
	declarations := &Declarations{l.items, total, names, complete, imports}
	return Surface{SharedDeclarations(declarations), l.locations()}
}

fn (l &Lowering) locations() []Origin {
	previous := l.previous or { return l.origins }
	if previous.origins[l.start..] == l.origins { return previous.origins }
	if l.start == 0 { return l.origins }
	mut origins := []Origin{cap: l.start + l.origins.len}
	origins << previous.origins[..l.start]
	origins << l.origins
	return origins
}

fn (mut l Lowering) collect(node Element, mut scope Scope) ?Scope {
	role := SurfaceNode.of(node.kind)
	if role == .pruned { return none }
	if role == .section {
		scope.flags.clear(.exported | .mutable)
		scope.flags |= Modifiers.read(node)
		owner := l.items[scope.parent] or { Item{} }
		if owner.kind in public_member_owners {
			scope.flags.set(.exported)
		}
		return none
	}
	modifiers := Modifiers.read(node)
	mut flags := scope.flags
	access := modifiers.has(.exported) || modifiers.has(.mutable)
	if node.kind == .field_declaration && access {
		flags.clear(.exported | .mutable)
	}
	flags |= modifiers
	if node.kind in [.comptime_if, .comptime_for, .comptime_expression] {
		flags.set(.conditional)
	}
	if node.kind in [.struct_type, .union_type] {
		flags.set(.scoped)
	}
	parent := scope.parent
	if role == .container {
		return Scope{ parent: parent, flags: flags, walk: node.children() }
	}
	method := StaticMethod.cast(node)
	if method != none { flags.set(.method) }
	names, sites, parameters := l.names(node, method)
	range := Span{node.start, node.end}
	start, end := node.documentation()
	docs := Span{start, end}
	origin := Origin{sites, names.len, range, Span.signature(node), docs}
	facts := l.templates.facts(node, flags, method, parameters)
	item := Item{
		SharedItemFacts: facts
		typ:             l.templates.declaration(node)
		kind:            node.kind
		names:           names
		parent:          if parent < 0 { -1 } else { parent + l.start }
		modifiers:       flags
	}
	slot := l.origins.len
	l.items << item
	l.origins << origin
	walk := node.children()
	if node.kind == .comptime_for {
		return Scope{ parent: parent, flags: flags, walk: walk }
	}
	mut child_flags := Modifiers.scoped
	if node.kind in public_member_owners {
		child_flags.set(.exported)
	}
	return Scope{ parent: slot, flags: child_flags, walk: walk }
}

fn (mut l Lowering) names(node Element, method ?StaticMethod) ([]string, []Span, ?&TypeParameters) {
	start := l.spans.len
	first := l.labels.len
	direct := if static_method := method {
		?Element(static_method.name)
	} else {
		Name.embedded(node)
	}
	if name := direct {
		l.spans << Span{name.start, name.end}
		l.labels << name.text()
	} else {
		for name in ast.Children.new[Name](node) {
			l.labels << name.text()
			l.spans << Span{name.start, name.end}
		}
	}
	declarations := l.spans.len
	parameters := l.templates.parameters(node, mut l.spans)
	if parameters == none { l.spans.trim(declarations) }
	return l.labels[first..], l.spans[start..], parameters
}
