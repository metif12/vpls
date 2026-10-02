module hir

import modules.ast { ReflectionLoop, SqlRegion }
import modules.syntax { Element, Walk }

fn (mut l BodyLowering) reflection_loop(node Element, parent ScopeId) {
	loop := ReflectionLoop.cast(node) or { return }
	scope := l.scope(parent, .inherit)
	mut bindings := loop.bindings
	for binding in bindings {
		l.binding(binding, .reflection, scope)
	}
	iterable := BodyFrame{
		scope: parent
		walk:  Walk.single(loop.iterable)
	}
	body := BodyFrame{ scope: scope, walk: loop.body.children() }
	steps := [iterable, body]!
	l.schedule(steps)
}

fn (mut l BodyLowering) conditional_regions(node Element, scope ScopeId) {
	mut children := node.children()
	children.node() or { return }
	frame := BodyFrame{ scope: scope, walk: children }
	l.enqueue(frame)
}

fn (mut l BodyLowering) sql_region(node Element, scope ScopeId) {
	region := SqlRegion.cast(node) or { return }
	role := match region.kind {
		.table { ReferenceKind.type_name }
		else { ReferenceKind.value }
	}
	if region.kind != .clauses {
		frame := BodyFrame{ scope: scope, role: role, walk: region.walk }
		l.enqueue(frame)
		return
	}
	start := l.frames.len
	mut children := region.walk
	for {
		child := children.seek(.sql_clause) or { break }
		frame := BodyFrame.region(child, scope)
		l.enqueue(frame)
	}
	l.reverse_pending(start)
}
