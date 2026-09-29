module hir

import modules.ast { Children, Function, Name }
import modules.syntax { Element, Walk }

struct LocalDeclaration {
	names Element
	kind  LocalKind
}

struct BodyFrame {
	scope   ScopeId
	binding ?LocalDeclaration
mut:
	walk Walk
}

struct BodyLowering {
mut:
	scope_ends      []int
	locals          []Local
	references      []Reference
	definitions     []Span
	local_sites     []NameSite[LocalId]
	reference_sites []NameSite[ReferenceId]
}

fn BodySource.lower(function Function, owner ItemId) ?BodySource {
	block := function.syntax.lookup(.block)?
	root := ScopeId{0}
	mut lowering := BodyLowering{
		scope_ends: [1]
	}
	if receiver := function.receiver() {
		lowering.declarations(receiver.syntax, .receiver, root)
	}
	for parameter in function.parameters() {
		lowering.declarations(parameter.syntax, .parameter, root)
	}
	mut frames := [BodyFrame{ scope: root, walk: block.children() }]
	for frames.len > 0 {
		mut frame := frames.pop()
		node := frame.walk.node() or {
			lowering.finish(frame)
			continue
		}
		frames << BodyFrame{ ...frame }
		next := lowering.visit(node, frame.scope) or { continue }
		frames << BodyFrame{ ...next }
	}
	lowering.local_sites.sort(a.selection.start < b.selection.start)
	body := &Body{lowering.scope_ends, lowering.locals, lowering.references}
	return BodySource{
		definitions: lowering.definitions
		owner:       owner
		range:       Span{function.syntax.start, function.syntax.end}
		body:        body
		locals:      lowering.local_sites
		references:  lowering.reference_sites
	}
}

fn (mut l BodyLowering) declarations(node Element,
	kind LocalKind, scope ScopeId) {
	for name in Children.new[Name](node) {
		l.declare(name.text(), Span{name.start, name.end}, kind, scope)
	}
}

fn (mut l BodyLowering) declare(name string, span Span,
	kind LocalKind, scope ScopeId) {
	if name == '_' || name.len == 0 {
		return
	}
	id := LocalId{l.locals.len}
	key := name.trim_string_left('@')
	l.locals << Local{key, scope, l.references.len, kind}
	l.definitions << span
	l.local_sites << NameSite[LocalId]{id, span}
}

fn (mut l BodyLowering) finish(frame BodyFrame) {
	l.scope_ends[frame.scope.index] = l.scope_ends.len
	binding := frame.binding or { return }
	mut names := binding.names.children()
	for {
		node := names.node() or { break }
		if node.kind != .name {
			continue
		}
		l.binding(node, binding.kind, frame.scope)
	}
}

fn (mut l BodyLowering) binding(node Element,
	kind LocalKind, scope ScopeId) {
	mut tokens := node.children()
	token := tokens.token() or { return }
	if token.token != .identifier {
		return
	}
	l.declare(token.text(), Span{token.start, token.end}, kind, scope)
}

fn (mut l BodyLowering) reference(node Element, scope ScopeId) {
	mut tokens := node.children()
	token := tokens.token() or { return }
	if token.token != .identifier {
		return
	}
	name := token.text().trim_string_left('@')
	if name == '_' {
		return
	}
	id := ReferenceId{l.references.len}
	span := Span{token.start, token.end}
	l.references << Reference{name, scope}
	l.reference_sites << NameSite[ReferenceId]{id, span}
}

fn (mut l BodyLowering) visit(node Element, parent ScopeId) ?BodyFrame {
	mut walk := node.children()
	match node.kind {
		.name {
			l.reference(node, parent)
			return none
		}
		.block, .for_statement, .match_branch {
			scope := ScopeId{l.scope_ends.len}
			l.scope_ends << l.scope_ends.len + 1
			return BodyFrame{ scope: scope, walk: walk }
		}
		.local_declaration, .iterator_clause {
			return BodyFrame.declaration(node, parent)
		}
		.if_expression { return BodyFrame.branch(node, parent) }
		.struct_declaration, .union_declaration, .enum_declaration,
		.type_declaration {
			l.declarations(node, .type_name, parent)
			return none
		}
		.call_expression { return BodyFrame.call(node, parent) }
		.struct_expression {
			walk.node() or { return none }
		}
		.assignment_statement, .return_statement, .defer_statement {}
		.assert_statement, .unsafe_expression, .labeled_statement {}
		.condition_clause, .for_clause, .range_expression {}
		.cast_expression, .type_test_expression {}
		.match_expression, .match_body, .expression_statement {}
		.expression_list, .prefix_expression, .binary_expression {}
		.postfix_expression, .group_expression, .map_expression {}
		.member_expression, .index_expression, .slice_expression {}
		.string_expression, .interpolation, .argument, .array_literal {}
		.construction_body, .field_initializer, .map_entry {}
		.update_expression, .launch_expression, .send_expression {}
		else { return none }
	}
	return BodyFrame{ scope: parent, walk: walk }
}

fn BodyFrame.declaration(node Element, scope ScopeId) ?BodyFrame {
	mut walk := node.children()
	names := walk.node()?
	operator := walk.token()?
	kind := match operator.token {
		.declare { LocalKind.variable }
		.kw_in { LocalKind.iterator }
		else { return none }
	}
	binding := LocalDeclaration{names, kind}
	return BodyFrame{scope, binding, walk}
}

fn BodyFrame.call(node Element, scope ScopeId) BodyFrame {
	callee := node.lookup(.member_expression) or {
		return BodyFrame{ scope: scope, walk: node.children() }
	}
	mut tokens := callee.children()
	mut implicit := false
	for {
		token := tokens.token() or { break }
		implicit = match true {
			token.matches('map'), token.matches('@map') { true }
			token.matches('filter'), token.matches('@filter') { true }
			token.matches('any'), token.matches('@any') { true }
			token.matches('all'), token.matches('@all') { true }
			else { false }
		}
	}
	walk := if implicit { callee.children() } else { node.children() }
	return BodyFrame{ scope: scope, walk: walk }
}

fn BodyFrame.branch(node Element, scope ScopeId) ?BodyFrame {
	if node.lookup(.guard_expression) != none {
		return none
	}
	return BodyFrame{ scope: scope, walk: node.children() }
}
