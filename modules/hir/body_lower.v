module hir

import modules.ast { Binding, Children, Function, Initializer, Name }
import modules.syntax { Element, Walk }

struct LocalDeclaration {
	names Element
	kind  LocalKind
}

struct BodyFrame {
	scope   ScopeId
	binding ?LocalDeclaration
	role    ReferenceKind
mut:
	walk Walk
}

fn BodyFrame.region(node Element, scope ScopeId) BodyFrame {
	walk := match node.kind {
		.block { node.children() }
		else { Walk.single(node) }
	}
	return BodyFrame{ scope: scope, walk: walk }
}

struct BodyLowering {
mut:
	scopes          []ScopeDraft
	locals          []Local
	references      []Reference
	definitions     LocalMap[Span]
	local_sites     []NameSite[LocalId]
	reference_sites []NameSite[ReferenceId]
	captures        LocalMap[ReferenceId]
	frames          []BodyFrame
}

fn BodySource.lower(function Function, owner ItemId) ?BodySource {
	block := function.syntax.lookup(.block)?
	root := ScopeId{0}
	mut lowering := BodyLowering{
		scopes: [ScopeDraft{root, root}]
	}
	lowering.parameters(function.syntax, root)
	if receiver := function.receiver() {
		lowering.declarations(receiver.syntax, .receiver, root)
	}
	for parameter in function.parameters() {
		lowering.declarations(parameter.syntax, .parameter, root)
	}
	frame := BodyFrame.region(block, root)
	lowering.enqueue(frame)
	lowering.run()
	lowering.local_sites.sort(a.selection.start < b.selection.start)
	lowering.reference_sites.sort(a.selection.start < b.selection.start)
	body := &Body{
		scopes:     LexicalScope.index(lowering.scopes)
		locals:     lowering.locals
		references: lowering.references
		captures:   lowering.captures
	}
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
		span := Span{name.start, name.end}
		l.declare(name.text(), span, kind, scope)
	}
}

fn (mut l BodyLowering) declare(name string, span Span,
	kind LocalKind, scope ScopeId) {
	key := name.trim_string_left('@')
	if key == '_' || key.len == 0 {
		return
	}
	id := LocalId{l.locals.len}
	l.locals << Local{key, scope, l.references.len, kind}
	l.definitions.insert(id, span)
	l.local_sites << NameSite[LocalId]{id, span}
}

fn (mut l BodyLowering) finish(frame BodyFrame) {
	binding := frame.binding or { return }
	l.bindings(binding.names, binding.kind, frame.scope)
}

fn (mut l BodyLowering) bindings(node Element,
	kind LocalKind, scope ScopeId) {
	for binding in Binding.names(node) {
		l.binding(binding, kind, scope)
	}
}

fn (mut l BodyLowering) binding(binding Binding,
	kind LocalKind, scope ScopeId) {
	token := binding.token
	span := Span{token.start, token.end}
	l.declare(token.text(), span, kind, scope)
}

fn (mut l BodyLowering) visit(node Element, frame BodyFrame) {
	parent := frame.scope
	match body_rules[int(node.kind)] {
		.skip {}
		.reference { l.reference(node, parent, frame.role) }
		.type_reference { l.reference(node, parent, .type_name) }
		.member { l.member(node, parent, frame.role) }
		.scope { l.scoped(node, parent) }
		.initializer { l.initializer(node, parent) }
		.branch { l.branch(node, parent) }
		.handler { l.handler(node, parent) }
		.closure { l.closure(node, parent) }
		.lambda { l.lambda(node, parent) }
		.type_declaration { l.type_declaration(node, parent) }
		.call { l.call(node, parent) }
		.construction { l.construction(node, parent) }
		.array { l.array(node, parent) }
		.builtin { l.builtin(node, parent) }
		.children { l.children(node, parent, frame.role) }
	}
}

fn (mut l BodyLowering) children(node Element, scope ScopeId,
	role ReferenceKind) {
	frame := BodyFrame{ scope: scope, role: role, walk: node.children() }
	l.enqueue(frame)
}

fn (mut l BodyLowering) scoped(node Element, parent ScopeId) {
	scope := l.scope(parent, .inherit)
	frame := BodyFrame{ scope: scope, walk: node.children() }
	l.enqueue(frame)
}

fn (mut l BodyLowering) construction(node Element, scope ScopeId) {
	mut walk := node.children()
	name := walk.node() or { return }
	typ := BodyFrame{
		scope: scope
		role:  .type_name
		walk:  Walk.single(name)
	}
	values := BodyFrame{ scope: scope, walk: walk }
	steps := [typ, values]!
	l.schedule(steps)
}

fn (mut l BodyLowering) enqueue(frame BodyFrame) {
	l.frames << BodyFrame{ ...frame }
}

fn (mut l BodyLowering) schedule[T](frames T) {
	for index := frames.len - 1; index >= 0; index-- {
		frame := frames[index]
		l.frames << BodyFrame{ ...frame }
	}
}

fn (mut l BodyLowering) run() {
	for l.frames.len > 0 {
		mut frame := l.frames.pop()
		node := frame.walk.node() or {
			l.finish(frame)
			continue
		}
		l.frames << BodyFrame{ ...frame }
		l.visit(node, frame)
	}
}

fn (mut l BodyLowering) initializer(node Element, scope ScopeId) {
	initializer := Initializer.cast(node) or { return }
	kind := if node.kind == .iterator_clause {
		LocalKind.iterator
	} else {
		LocalKind.variable
	}
	binding := LocalDeclaration{initializer.names, kind}
	frame := BodyFrame{
		scope:   scope
		binding: binding
		walk:    initializer.values
	}
	l.enqueue(frame)
}

fn (mut l BodyLowering) call(node Element, scope ScopeId) {
	callee := BodyFrame.implicit_receiver(node) or {
		l.children(node, scope, .value)
		return
	}
	walk := if BodyFrame.explicit_argument(node) {
		node.children()
	} else {
		Walk.single(callee)
	}
	frame := BodyFrame{ scope: scope, walk: walk }
	l.enqueue(frame)
}

fn BodyFrame.implicit_receiver(node Element) ?Element {
	callee := node.lookup(.member_expression)?
	mut tokens := callee.children()
	mut name := tokens.token()?
	for {
		token := tokens.token() or { break }
		name = token
	}
	return match true {
		name.matches('map'), name.matches('@map') { callee }
		name.matches('filter'), name.matches('@filter') { callee }
		name.matches('any'), name.matches('@any') { callee }
		name.matches('all'), name.matches('@all') { callee }
		else { none }
	}
}

fn BodyFrame.explicit_argument(node Element) bool {
	mut children := node.children()
	children.node() or { return false }
	mut argument := children.node() or { return false }
	for {
		wrapped := match argument.kind {
			.group_expression, .argument { true }
			else { false }
		}
		if !wrapped {
			break
		}
		mut inner := argument.children()
		argument = inner.node() or { return false }
	}
	return match argument.kind {
		.function_expression, .lambda_expression { true }
		else { false }
	}
}
