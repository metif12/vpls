module hir

import modules.ast { DeclarationKind, Name, StaticMethod }
import modules.syntax { Element, Kind, Walk }

enum SurfaceNode {
	pruned
	container
	section
	auxiliary
	region
}

fn SurfaceNode.of(kind Kind) SurfaceNode {
	match kind {
		.block, .unparsed_body, .function_expression { return .pruned }
		.name, .declaration_name, .literal, .named_type, .qualified_type {
			return .pruned
		}
		.member_section { return .section }
		.import_declaration { return .region }
		.embedded_type, .comptime_for { return .auxiliary }
		else {}
	}
	return if DeclarationKind.from(kind) != none { .region } else { .container }
}

const public_member_owners = [
	Kind.enum_declaration,
	.interface_declaration,
	.sum_declaration,
]!

struct Scope {
mut:
	parent int
	flags  Modifiers
	walk   Walk
}

fn (mut s Scope) enter(node Element, role SurfaceNode, items []Item) ?Scope {
	if role == .pruned { return none }
	if role == .section {
		s.flags.clear(.exported | .mutable)
		s.flags |= Modifiers.read(node)
		if s.parent < 0 { return none }
		kind := items[s.parent].kind
		if kind in public_member_owners { s.flags.set(.exported) }
		return none
	}
	mut flags := s.flags
	kind := node.kind
	if kind in [.comptime_if, .comptime_for, .comptime_expression] {
		flags.set(.conditional)
	}
	match kind {
		.struct_type, .union_type { flags.set(.scoped) }
		.global_declaration { flags |= Modifiers.read(node) }
		else {}
	}
	return Scope{s.parent, flags, node.children()}
}

struct Lowering {
	start int
mut:
	branches  ast.ImportBranches
	templates TypeTemplates
	items     []Item
	origins   []Origin
	spans     []Span
	labels    []string
}

fn (mut l Lowering) walk(root Scope) {
	mut scopes := []Scope{}
	scopes << root
	for scopes.len > 0 {
		last := scopes.len - 1
		child := scopes[last].walk.node()
		if child == none { scopes.delete_last() }
		node := child or { continue }
		role := SurfaceNode.of(node.kind)
		mut next := scopes[last].enter(node, role, l.items) or { continue }
		if role in [.region, .auxiliary] { l.declare(node, mut next) }
		scopes << next
	}
}

fn (mut l Lowering) relocate(tail []Origin, offset int) {
	l.spans.ensure_cap(l.spans.len + tail.len)
	l.origins.ensure_cap(l.origins.len + tail.len)
	for row in tail {
		first := l.spans.len
		for site in row.sites { l.spans << site.shift(offset) }
		spans := l.spans
		l.origins << row.shifted(spans[first..], offset)
	}
}

fn (o Origin) shifted(sites []Span, offset int) Origin {
	header := o.signature
	full := header.with_members + offset
	signature := SignatureSpan{header.Span.shift(offset), full}
	mut docs := o.documentation
	if docs.end > 0 { docs = docs.shift(offset) }
	return Origin{
		...o
		sites:         sites
		range:         o.range.shift(offset)
		signature:     signature
		documentation: docs
	}
}

fn (l &Lowering) revised[T](before []T, patch []T, stop int) []T {
	if before[l.start..stop] == patch { return before }
	if l.start == 0 && stop == before.len { return patch }
	size := before.len - stop + l.start + patch.len
	mut result := []T{cap: size}
	result << before[..l.start]
	result << patch
	result << before[stop..]
	return result
}

fn (mut l Lowering) declare(node Element, mut scope Scope) {
	mut flags := scope.flags
	parent := scope.parent
	modifiers := Modifiers.read(node)
	access := modifiers.has(.exported) || modifiers.has(.mutable)
	if node.kind == .field_declaration && access {
		flags.clear(.exported | .mutable)
	}
	flags |= modifiers
	method := StaticMethod.cast(node)
	if method != none { flags.set(.method) }
	first := l.spans.len
	names := l.names(node, method)
	range := Span{node.start, node.end}
	start, end := node.documentation()
	docs := Span{start, end}
	signature := SignatureSpan.read(node)
	params := l.templates.signature(node, signature.start, mut l.spans)
	spans := l.spans
	origin := Origin{
		sites:         spans[first..]
		name_count:    names.len
		range:         range
		signature:     signature
		documentation: docs
		formals:       params.sites
	}
	facts := l.facts(node, flags, method, params)
	item := Item{
		SharedItemFacts: facts
		type_data:       l.templates.declaration(node)
		kind:            node.kind
		names:           names
		parent:          if parent < 0 { -1 } else { parent + l.start }
		modifiers:       flags
	}
	slot := l.origins.len
	l.items << item
	l.origins << origin
	if node.kind == .comptime_for {
		scope.flags = flags
		return
	}
	scope.parent = slot
	scope.flags = .scoped
	if node.kind in public_member_owners { scope.flags.set(.exported) }
}

fn (mut l Lowering) names(node Element, method ?StaticMethod) []string {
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
			if !name.syntax.has_complete_header() { continue }
			l.labels << name.text()
			l.spans << Span{name.start, name.last.end}
		}
	}
	return l.labels[first..]
}
