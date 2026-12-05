module hir

import modules.ast {
	Binding,
	Children,
	Function,
	Initializer,
	NamePath,
	NominalHead,
	Parameter,
}
import modules.lexer { Identifier }
import modules.syntax { Element, Walk }

struct NestedFunction {
	scope  ScopeId
	syntax Element
}

struct LexicalScope {
	parent   ScopeId
	boundary ScopeId
	function int
}

type LexicalScopes = []LexicalScope

fn (scopes LexicalScopes) environment(scope ScopeId) LexicalScope {
	if scope == root_scope { return LexicalScope{root_scope, root_scope, 0} }
	return scopes[scope.index - 1]
}

@[params]
struct ScopeOrigin {
	isolated bool
	function ?Element
}

fn (mut l BodyLowering) scope(parent ScopeId, origin ScopeOrigin) ScopeId {
	id := ScopeId{l.scopes.len + 1}
	outer := l.scopes.environment(parent)
	boundary := if origin.isolated { id } else { outer.boundary }
	mut function := outer.function
	if node := origin.function {
		l.functions << NestedFunction{id, node}
		function = l.functions.len
	}
	l.scopes << LexicalScope{parent, boundary, function}
	return id
}

fn (mut l BodyLowering) branch(node Element, scope ScopeId) {
	guard := node.lookup(.guard_expression) or {
		l.children(node, scope, .value)
		return
	}
	initializer := Initializer.cast(guard) or { return }
	mut children := node.children()
	children.skip_children(guard)
	block := children.seek(.block) or { return }
	positive := l.scope(scope)
	start := l.locals.len
	l.bindings(initializer.names, .guard, positive)
	end := l.locals.len
	if failure := children.node() {
		negative := l.scope(scope)
		l.locals << Local{'err', negative, l.references.len, .implicit, false}
		recovery := BodyFrame.region(failure, negative)
		l.work.frames << recovery
	}
	success := BodyFrame.region(block, positive)
	l.work.frames << success
	expression := initializer.value() or {
		condition := BodyFrame{ scope: scope, walk: initializer.values }
		l.work.frames << condition
		return
	}
	origin := l.value(expression, scope) or { return }
	typ := l.project(origin, .unwrap)
	l.local_types(start, end, typ)
}

fn (mut l BodyLowering) handler(node Element, scope ScopeId) ?Element {
	mut children := node.children()
	operand := children.node()?
	block := children.seek(.block)?
	inner := l.scope(scope)
	l.locals << Local{'err', inner, l.references.len, .implicit, false}
	handler := BodyFrame.region(block, inner)
	l.work.frames << handler
	return operand
}

fn (mut l BodyLowering) closure(node Element, parent ScopeId) {
	function := Function.cast(node) or { return }
	block := node.lookup(.block) or { return }
	signature_scope := l.scope(parent)
	l.parameters(node, signature_scope)
	scope := l.scope(signature_scope, isolated: true, function: node)
	l.capture_list(node, parent, scope)
	l.arguments(function, signature_scope, scope)
	signature := BodyFrame{
		scope: signature_scope
		walk:  node.prefix(.block)
	}
	body := BodyFrame.region(block, scope)
	l.work.frames << body
	l.work.frames << signature
}

fn (mut l BodyLowering) capture_list(node Element,
	parent ScopeId, scope ScopeId) {
	captures := node.lookup(.closure_bindings) or { return }
	for binding in Children.new[Binding](captures) {
		token := binding.token
		spelling := token.borrowed_text()
		if Identifier.unescape(spelling) == '_' { continue }
		id := l.path_part(token, parent, kind: .capture)
		name := l.references[id.index].name
		l.locals << Local{name, scope, id.index + 1, .capture, binding.mutable}
	}
}

fn (mut l BodyLowering) lambda(node Element, parent ScopeId) {
	mut children := node.children()
	parameters := children.seek(.lambda_parameters) or { return }
	scope := l.scope(parent, function: node)
	l.bindings(Binding.names(parameters), .parameter, scope)
	body := children.node() or { return }
	frame := BodyFrame.region(body, scope)
	l.work.frames << frame
}

struct MatchPatterns {
	subject ?ValueOrigin
}

fn (mut l BodyLowering) match_subject(node Element, scope ScopeId) {
	mut parts := node.children()
	head := parts.node() or { return }
	body := parts.seek(.match_body) or {
		l.children(node, scope, .value)
		return
	}
	subject := l.value(head, scope)
	l.work.frames << BodyFrame{scope, MatchPatterns{subject}, body.children()}
}

fn (mut l BodyLowering) match_arm(node Element, parent ScopeId, subject ?ValueOrigin) {
	scope := l.scope(parent)
	arm := ast.VariantPattern.cast(node) or {
		l.children(node, scope, .value)
		if value := subject { l.enum_patterns(node, scope, value) }
		return
	}
	l.work.frames << BodyFrame.region(arm.block, scope)
	constructor := l.value(arm.callee, parent, role: .callee) or { return }
	if value := subject {
		l.require_value(value)
		id := constructor.reference() or { return }
		l.expectations.append(id, MatchedValue{value})
	}
	first := l.locals.len
	l.binding(arm.binding, .pattern, scope)
	l.local_types(first, l.locals.len, l.project(constructor, .payload))
}

fn (mut l BodyLowering) enum_patterns(branch Element, scope ScopeId,
	subject ValueOrigin) {
	patterns := branch.lookup(.match_patterns) or { return }
	for pattern in patterns.children() {
		if pattern.kind != .match_pattern { continue }
		token := ast.Selector.implicit(pattern) or { continue }
		l.implicit(token, scope, MatchedValue{subject})
	}
}

fn (mut l BodyLowering) return_value(node Element, scope ScopeId) {
	list := node.lookup(.expression_list) or { return }
	value := list.children().only_node() or {
		l.children(list, scope, .value)
		return
	}
	shorthand := ast.Selector.implicit(value)
	if !l.work.check_types && shorthand == none {
		l.children(list, scope, .value)
		return
	}
	expected := l.return_type(scope) or {
		l.children(list, scope, .value)
		return
	}
	l.expected_value(value, scope, expected)
}

fn (mut l BodyLowering) return_type(scope ScopeId) ?ExpectedType {
	index := l.scopes.environment(scope).function
	if index == 0 { return FunctionResult{} }
	function := l.functions[index - 1]
	result := Children.new[ast.TypeRef](function.syntax).only()?
	typ := ShapedType.lower(result, .nominal)?
	return ExpectedType(l.type_value(typ, function.scope))
}

fn (mut l BodyLowering) binary(node Element, scope ScopeId) {
	mut parts := node.children()
	left := parts.node() or { return }
	op := parts.token() or { return }
	right := parts.node() or { return }
	if op.token !in [.equal, .not_equal] {
		l.children(node, scope, .value)
		return
	}
	token := ast.Selector.implicit(right) or {
		l.children(node, scope, .value)
		return
	}
	origin := l.value(left, scope) or { return }
	l.implicit(token, scope, MatchedValue{origin})
}

fn (mut l BodyLowering) select_arm(node Element, parent ScopeId) {
	block := node.lookup(.block) or { return }
	mut head := node.prefix(.block)
	mut children := node.children()
	first := children.node() or { return }
	scope := l.scope(parent)
	received := if first.kind == .local_declaration {
		initializer := Initializer.cast(first) or { return }
		head = initializer.values
		initializer.receive()
	} else {
		none
	}
	if binding := received {
		l.binding(binding, .receive, scope)
	}
	condition := BodyFrame{ scope: parent, walk: head }
	body := BodyFrame.region(block, scope)
	l.work.frames << body
	l.work.frames << condition
}

fn (mut l BodyLowering) assembly_operand(node Element, scope ScopeId) {
	mut values := node.after(.left_paren) or { return }
	expression := values.node() or { return }
	l.work.frames << BodyFrame.region(expression, scope)
}

fn (mut l BodyLowering) reflection_loop(node Element, parent ScopeId) {
	if l.work.check_types { return }
	mut values := node.after(.kw_in) or { return }
	value := values.node() or { return }
	if value.kind in [.missing, .error, .comptime_block] { return }
	block := node.lookup(.comptime_block) or { return }
	mut tokens := block.children()
	opening := tokens.token() or { return }
	if opening.token != .left_brace { return }
	scope := l.scope(parent)
	for child in node.children() {
		if child.kind != .parameter_name { continue }
		binding := Binding.cast(child) or { continue }
		l.binding(binding, .reflection, scope)
	}
	iterable := BodyFrame{ scope: parent, walk: Walk.single(value) }
	body := BodyFrame{ scope: scope, walk: block.children() }
	l.work.frames << body
	l.work.frames << iterable
}

fn (mut l BodyLowering) conditional_regions(node Element, scope ScopeId) {
	mut children := node.children()
	condition := children.node() or { return }
	if l.work.check_types && condition.kind != .type_test_expression { return }
	frame := BodyFrame{ scope: scope, walk: children }
	l.work.frames << frame
}

const sql_reference_roles = {
	'insert': ReferenceKind.value
	'upsert': ReferenceKind.value
	'update': ReferenceKind.value
	'create': ReferenceKind.value
	'drop':   ReferenceKind.value
	'limit':  ReferenceKind.value
	'offset': ReferenceKind.value
	'from':   ReferenceKind.type_name
	'into':   ReferenceKind.type_name
	'join':   ReferenceKind.type_name
	'left':   ReferenceKind.type_name
	'right':  ReferenceKind.type_name
	'inner':  ReferenceKind.type_name
	'full':   ReferenceKind.type_name
	'cross':  ReferenceKind.type_name
}

fn (mut l BodyLowering) sql_region(node Element, scope ScopeId) {
	mut children := node.children()
	mut keyword := children.token() or { return }
	if keyword.matches('dynamic') {
		keyword = children.token() or { return }
	}
	word := keyword.borrowed_text()
	if word == 'set' {
		value := children.node() or { return }
		if value.kind == .field_initializer { return }
		l.work.frames << BodyFrame.region(value, scope)
		return
	}
	if word !in ['select', 'delete'] {
		role := sql_reference_roles[word] or { return }
		frame := BodyFrame{ scope: scope, role: role, walk: children }
		l.work.frames << frame
		return
	}
	start := l.work.frames.len
	for {
		child := children.seek(.sql_clause) or { break }
		l.work.frames << BodyFrame.region(child, scope)
	}
	l.work.reverse_frames(start)
}

fn (mut l BodyLowering) reference(node Element, scope ScopeId,
	kind ReferenceKind) {
	if path := NamePath.cast(node) {
		l.path(path, scope, kind)
		return
	}
	mut children := node.children()
	head := NominalHead.cast(children.node() or { return }) or { return }
	mut id := l.nominal(head, scope)
	for token in children {
		if !token.is_significant_token() || !token.token.is_word() { continue }
		use := id.member(kind)
		id = l.path_part(token, scope, use)
	}
}

fn (mut l BodyLowering) path(path NamePath, scope ScopeId,
	kind ReferenceKind) ReferenceId {
	mut receiver := l.path_part(path.root, scope, kind: kind)
	for name in path.members {
		use := receiver.member(kind)
		receiver = l.path_part(name, scope, use)
	}
	return receiver
}

fn (mut l BodyLowering) member(kind ReferenceKind,
	operand MemberOperand) ReferenceUse {
	if operand is ValueOrigin {
		if id := operand.direct_reference() {
			return id.member(kind)
		}
		l.require_value(operand)
	}
	slot := l.operands.len
	l.operands << operand
	return ReferenceUse{slot, .stored, kind, false}
}

fn (mut l BodyLowering) path_part(token Element, scope ScopeId,
	use ReferenceUse) ReferenceId {
	id := ReferenceId{l.references.len}
	spelling := if token.token == .dot { '' } else { token.borrowed_text() }
	name := l.work.names.intern(Identifier.unescape(spelling))
	if use.source == .reference {
		l.references[use.slot].needed = true
	}
	l.references << Reference{use, name, scope}
	if use.kind != .signature_type {
		l.reference_sites.append(id, Span{token.start, token.end})
	}
	return id
}

fn (mut l BodyLowering) require_value(origin ValueOrigin) {
	id := origin.reference() or { return }
	l.references[id.index].needed = true
}

fn (mut l BodyLowering) builtin(node Element, scope ScopeId) {
	mut children := node.children()
	keyword := children.token() or { return }
	if keyword.token != .kw_offsetof {
		l.children(node, scope, .value)
		return
	}
	typ := children.node() or { return }
	head := NominalHead.cast(typ) or {
		frame := BodyFrame.region(typ, scope)
		l.work.frames << frame
		return
	}
	receiver := l.nominal(head, scope)
	field := children.node() or { return }
	mut tokens := field.children()
	name := tokens.token() or { return }
	valid := name.token.is_word()
	if valid && tokens.token() == none {
		use := receiver.member(.layout_field)
		l.path_part(name, scope, use)
	}
}

fn (mut l BodyLowering) nominal(head NominalHead, scope ScopeId) ReferenceId {
	receiver := l.path(head.path, scope, .type_name)
	walk := head.arguments or { return receiver }
	l.specialize(receiver, walk)
	frame := BodyFrame{scope, ReferenceKind.type_name, walk}
	l.work.frames << frame
	return receiver
}

fn (mut l BodyLowering) specialize(id ReferenceId, arguments Walk) {
	actual := TypeArguments.read(arguments) or { TypeArguments{} }
	l.applications.append(id, actual)
}

fn (mut l BodyLowering) type_declaration(node Element, parent ScopeId) {
	l.declarations(node, .type_name, parent, none)
	isolated := node.kind !in [.type_declaration, .sum_declaration]
	scope := l.scope(parent, isolated: isolated)
	l.parameters(node, scope)
	l.children(node, scope, .value)
}

fn (mut l BodyLowering) aggregate(node Element, parent ScopeId) {
	scope := l.scope(parent, isolated: true)
	l.children(node, scope, .value)
}

fn (mut l BodyLowering) type_value(typ ShapedType,
	scope ScopeId) ValueOrigin {
	reference := l.path(typ.head.path, scope, .signature_type)
	if args := typ.head.arguments { l.specialize(reference, args) }
	l.annotations.append(reference, typ.shape)
	return l.project(ValueOrigin{ root: reference }, .typed)
}

fn (mut l BodyLowering) parameters(node Element, scope ScopeId) {
	list := node.lookup(.generic_parameters) or { return }
	for parameter in Children.new[ast.GenericParameter](list) {
		token := parameter.name
		span := Span{token.start, token.end}
		origin := LocalOrigin{span, span, false}
		name := token.borrowed_text()
		l.declare(name, origin, .type_parameter, scope)
	}
}

fn (mut l BodyLowering) arguments(function Function,
	signature ScopeId, scope ScopeId) {
	receiver := function.receiver()
	parameters := function.parameters()
	mut types := []?ValueOrigin{}
	if parameter := receiver {
		types << l.parameter_type(parameter, signature)
	}
	for parameter in parameters {
		types << l.parameter_type(parameter, signature)
	}
	mut index := 0
	if parameter := receiver {
		l.declarations(parameter.syntax, .receiver, scope, types[index])
		index++
	}
	for parameter in parameters {
		l.declarations(parameter.syntax, .parameter, scope, types[index])
		index++
	}
}

fn (mut l BodyLowering) parameter_type(parameter Parameter,
	scope ScopeId) ?ValueOrigin {
	typ := ShapedType.lower(parameter.typ()?, .nominal)?
	return l.type_value(typ, scope)
}
