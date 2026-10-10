module hir

import modules.lexer { Identifier }
import modules.ast { Binding, Children, Initializer, Name }
import modules.syntax { Element, Walk }

struct LocalDeclaration {
	names Element
	kind  LocalKind
	typ   ?ValueOrigin
}

enum BodyFinish as u8 {
	none
	declaration
}

struct BodyFrame {
	scope  ScopeId
	finish BodyFinish
	role   ReferenceKind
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
	scopes               []ScopeDraft
	locals               []Local
	references           []Reference
	definitions          LocalMap[LocalOrigin]
	local_sites          []NameSite[LocalId]
	reference_sites      []NameSite[ReferenceId]
	captures             LocalMap[ReferenceId]
	types                LocalMap[ValueOrigin]
	frames               []BodyFrame
	pending_declarations []LocalDeclaration
	value_steps          []ValueStep
	projections          []ValueUse
	annotations          []TypeAnnotation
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
		scopes:      LexicalScope.index(lowering.scopes)
		projections: lowering.projections
		annotations: lowering.annotations
		locals:      lowering.locals
		references:  lowering.references
		captures:    lowering.captures
		types:       lowering.types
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
	kind LocalKind, scope ScopeId, typ ?ValueOrigin) {
	start := l.locals.len
	signature := Span.signature(node)
	for name in Children.new[Name](node) {
		span := Span{name.start, name.end}
		origin := LocalOrigin{span, signature}
		l.declare(name.text(), origin, kind, scope)
	}
	if origin := typ {
		l.local_types(start, l.locals.len, origin)
	}
}

fn (mut l BodyLowering) declare(name string, origin LocalOrigin,
	kind LocalKind, scope ScopeId) {
	key := Identifier.unescape(name)
	if key == '_' || key.len == 0 {
		return
	}
	id := LocalId{l.locals.len}
	l.locals << Local{key, scope, l.references.len, kind}
	l.definitions.insert(id, origin)
	l.local_sites << NameSite[LocalId]{id, origin.selection}
}

fn (mut l BodyLowering) finish(frame BodyFrame) {
	if frame.finish == .none { return }
	binding := l.pending_declarations.pop()
	start := l.locals.len
	l.bindings(binding.names, binding.kind, frame.scope)
	if typ := binding.typ {
		l.local_types(start, l.locals.len, typ)
	}
}

fn (mut l BodyLowering) local_types(start int, end int, typ ValueOrigin) {
	for index in start .. end {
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
	origin := LocalOrigin{span, span}
	l.declare(token.text(), origin, kind, scope)
}

fn (mut l BodyLowering) visit(node Element, frame BodyFrame) {
	parent := frame.scope
	match body_rules[int(node.kind)] {
		.skip {}
		.value { l.value(node, parent, frame.role) }
		.type_reference { l.reference(node, parent, .type_name) }
		.scope { l.scoped(node, parent) }
		.initializer { l.initializer(node, parent) }
		.branch { l.branch(node, parent) }
		.select_arm { l.select_arm(node, parent) }
		.assembly_operand { l.assembly_operand(node, parent) }
		.reflection_loop { l.reflection_loop(node, parent) }
		.conditional_regions { l.conditional_regions(node, parent) }
		.sql_region { l.sql_region(node, parent) }
		.closure { l.closure(node, parent) }
		.lambda { l.lambda(node, parent) }
		.type_declaration { l.type_declaration(node, parent) }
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

fn (mut l BodyLowering) enqueue(frame BodyFrame) {
	l.frames << BodyFrame{ ...frame }
}

fn (mut l BodyLowering) schedule[T](frames T) {
	for index := frames.len - 1; index >= 0; index-- {
		frame := frames[index]
		l.enqueue(frame)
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
		last := l.frames.len - 1
		node := l.frames[last].walk.node() or {
			l.finish(l.frames.pop())
			continue
		}
		frame := l.frames[last]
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
	frame := BodyFrame{
		scope:  scope
		finish: .declaration
		walk:   initializer.values
	}
	value := if kind == .variable { initializer.value() } else { none }
	expression := value or {
		l.pending_declarations << binding
		l.enqueue(frame)
		return
	}
	completion := BodyFrame{ ...frame, walk: Walk.empty(expression.tree) }
	l.enqueue(completion)
	origin := l.value(expression, scope, .value)
	l.pending_declarations << LocalDeclaration{ ...binding, typ: origin }
}
