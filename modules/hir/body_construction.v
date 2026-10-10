module hir

import modules.ast { ArrayEntry, Children, FieldLabel, NominalHead }
import modules.syntax { Element, Walk }

fn (mut l BodyLowering) container(node Element,
	scope ScopeId) ?ValueOrigin {
	mut outer := TypeLayer.nominal
	if node.kind == .array_initializer {
		l.array(node, scope)
		mut children := node.children()
		children.token()?
		fixed := children.next()?.token != .right_bracket
		outer = if fixed { .fixed_array } else { .array }
	} else {
		l.children(node, scope, .value)
	}
	mut types := Children.new[ast.TypeRef](node)
	typ := ShapedType.lower(types.next()?, outer)?
	return l.type_value(typ, scope)
}

fn (mut l BodyLowering) construction(node Element,
	scope ScopeId) ?ValueOrigin {
	mut walk := node.children()
	name := walk.node()?
	values := BodyFrame{ scope: scope, walk: walk }
	l.enqueue(values)
	head := NominalHead.cast(name) or {
		typ := BodyFrame{scope, .none, .type_name, Walk.single(name)}
		l.enqueue(typ)
		return none
	}
	receiver := l.nominal(head, scope)
	if fields := node.lookup(.construction_body) {
		l.field_labels(fields, receiver, scope)
	}
	return l.project(ValueOrigin{ reference: receiver }, .construct)
}

fn (mut l BodyLowering) field_labels(node Element,
	receiver ReferenceId, scope ScopeId) {
	origin := ValueOrigin{ reference: receiver }
	for field in Children.new[FieldLabel](node) {
		l.path_part(field.token, scope, .field, origin)
	}
}

fn (mut l BodyLowering) array(node Element, scope ScopeId) {
	start := l.frames.len
	frame := BodyFrame{
		scope: scope
		walk:  node.prefix(.construction_body)
	}
	l.enqueue(frame)
	fields := node.lookup(.construction_body) or { return }
	for entry in Children.new[ArrayEntry](fields) {
		l.array_entry(entry, scope)
	}
	l.reverse_pending(start)
}

fn (mut l BodyLowering) array_entry(entry ArrayEntry, parent ScopeId) {
	scope := match entry.kind {
		.dimension { parent }
		.element { l.scope(parent, .inherit) }
	}
	if entry.kind == .element {
		l.locals << Local{'index', scope, l.references.len, .implicit}
	}
	frame := BodyFrame{ scope: scope, walk: entry.values }
	l.enqueue(frame)
}
