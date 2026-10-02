module hir

import modules.ast { Binding, Children, FieldLabel, Initializer, Name }
import modules.syntax { Element, Walk }

struct LocalDeclaration {
	names Element
	kind  LocalKind
	typ   ?ReferenceId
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
	types           LocalMap[ReferenceId]
	frames          []BodyFrame
}

fn BodySource.lower[T](view T, owner ItemId) ?BodySource {
	root := ScopeId{0}
	mut lowering := BodyLowering{
		scopes: [ScopeDraft{root, root}]
	}
	mut region := view.syntax
	$if T is ast.Function {
		region = view.syntax.lookup(.block)?
		lowering.parameters(view.syntax, root)
		lowering.arguments(view, root, root)
	} $else $if T !is ast.ValueInitializer && T !is ast.EnumBody {
		$compile_error('expected a function, initializer or enumeration')
	}
	frame := BodyFrame.region(region, root)
	lowering.enqueue(frame)
	lowering.run()
	lowering.local_sites.sort(a.selection.start < b.selection.start)
	lowering.reference_sites.sort(a.selection.start < b.selection.start)
	body := &Body{
		scopes:     LexicalScope.index(lowering.scopes)
		locals:     lowering.locals
		references: lowering.references
		captures:   lowering.captures
		types:      lowering.types
	}
	return BodySource{
		definitions: lowering.definitions
		owner:       owner
		range:       Span{region.start, region.end}
		body:        body
		locals:      lowering.local_sites
		references:  lowering.reference_sites
	}
}

fn (mut l BodyLowering) declarations(node Element,
	kind LocalKind, scope ScopeId, typ ?ReferenceId) {
	start := l.locals.len
	for name in Children.new[Name](node) {
		span := Span{name.start, name.end}
		l.declare(name.text(), span, kind, scope)
	}
	if origin := typ {
		l.local_types(start, origin)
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
	start := l.locals.len
	l.bindings(binding.names, binding.kind, frame.scope)
	if typ := binding.typ {
		l.local_types(start, typ)
	}
}

fn (mut l BodyLowering) local_types(start int, typ ReferenceId) {
	for index in start .. l.locals.len {
		l.types.insert(LocalId{index}, typ)
	}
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
		.select_arm { l.select_arm(node, parent) }
		.assembly_operand { l.assembly_operand(node, parent) }
		.reflection_loop { l.reflection_loop(node, parent) }
		.conditional_regions { l.conditional_regions(node, parent) }
		.sql_region { l.sql_region(node, parent) }
		.handler { l.handler(node, parent) }
		.closure { l.closure(node, parent) }
		.lambda { l.lambda(node, parent) }
		.type_declaration { l.type_declaration(node, parent) }
		.call { l.call(node, parent) }
		.construction { l.construction(node, parent, none) }
		.array { l.array(node, parent) }
		.aggregate { l.aggregate(node, parent) }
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

fn (mut l BodyLowering) construction(node Element, scope ScopeId,
	binding ?LocalDeclaration) {
	mut walk := node.children()
	name := walk.node() or { return }
	typ := BodyFrame{
		scope: scope
		role:  .type_name
		walk:  Walk.single(name)
	}
	head := ast.NominalHead.cast(name) or {
		values := BodyFrame{ scope: scope, binding: binding, walk: walk }
		l.enqueue(values)
		l.enqueue(typ)
		return
	}
	start := l.frames.len
	receiver := l.nominal(head, scope)
	declaration := if local := binding {
		?LocalDeclaration(LocalDeclaration{ ...local, typ: receiver })
	} else {
		none
	}
	values := BodyFrame{ scope: scope, binding: declaration, walk: walk }
	l.enqueue(values)
	l.reverse_pending(start)
	fields := node.lookup(.construction_body) or { return }
	l.field_labels(fields, receiver, scope)
}

fn (mut l BodyLowering) field_labels(node Element,
	receiver ReferenceId, scope ScopeId) {
	for field in Children.new[FieldLabel](node) {
		l.path_part(field.token, scope, .field, receiver)
	}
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

fn (mut l BodyLowering) reverse_pending(start int) {
	mut left := start
	mut right := l.frames.len - 1
	for left < right {
		front, back := l.frames[left], l.frames[right]
		l.frames[left], l.frames[right] = back, front
		left++
		right--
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
	binding := LocalDeclaration{ names: initializer.names, kind: kind }
	value := if kind == .variable { initializer.construction() } else { none }
	if construction := value {
		l.construction(construction, scope, binding)
		return
	}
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
