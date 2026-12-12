module hir

import modules.ast {
	Binding,
	Children,
	Function,
	Assignment,
	NamePath,
	NominalHead,
	Parameter,
	TypeRef,
}
import modules.lexer { Identifier }
import modules.syntax { Element, Kind, Walk }

const function_kinds = [Kind.function_expression, .lambda_expression]!

struct NestedFunction {
	scope ScopeId
	parts []TypeRef
}

fn NestedFunction.read(node Element, scope ScopeId) NestedFunction {
	typ := Children.new[TypeRef](node).only() or {
		return NestedFunction{ scope: scope }
	}
	tuple := ResultList.read(typ) or { return NestedFunction{scope, [typ]} }
	mut parts := []TypeRef{}
	for part in tuple.items { parts << part }
	return NestedFunction{scope, parts}
}

struct LexicalScope {
	parent   ScopeId
	boundary ScopeId
	function int
mut:
	argument ?int
	interval Span
}

type LexicalScopes = []LexicalScope

fn (mut scopes LexicalScopes) index_subtrees() {
	scopes[0].interval = Span{0, 1}
	if scopes.len == 1 { return }
	mut sizes := []int{len: scopes.len, init: 1}
	for i := scopes.len - 1; i > 0; i-- {
		parent := scopes[i].parent.index
		sizes[parent] += sizes[i]
	}
	for i in 1 .. scopes.len {
		parent := scopes[i].parent.index
		outer := scopes[parent].interval
		start := outer.end
		scopes[parent].interval = Span{outer.start, start + sizes[i]}
		scopes[i].interval = Span{start, start + 1}
	}
}

fn (mut l BodyLowering) scope(parent ScopeId, owner ?Element) ScopeId {
	id := ScopeId{l.scopes.len}
	outer := l.scopes[parent.index]
	mut boundary := outer.boundary
	mut function := outer.function
	if node := owner {
		alias := node.kind in [.type_declaration, .sum_declaration]
		if !alias && node.kind != .lambda_expression { boundary = id }
	}
	if owner != none && owner.kind in function_kinds {
		l.functions << NestedFunction.read(owner, id)
		function = l.functions.len
	}
	l.scopes << LexicalScope{
		parent:   parent
		boundary: boundary
		function: function
	}
	return id
}

fn (mut l BodyLowering) error_scope(parent ScopeId) ScopeId {
	scope := l.scope(parent)
	l.locals << Local{'err', scope, l.references.len, .implicit, false}
	return scope
}

fn (mut l BodyLowering) handler(node Element, scope ScopeId) ?Operand {
	mut children := node.children()
	operand := children.node()?
	block := children.seek(.block)?
	inner := l.error_scope(scope)
	l.frames << BodyFrame.region(block, inner)
	mut tokens := block.walk()
	tokens.token()?
	literal := tokens.token()?.token == .kw_none
	keep := literal && tokens.token()?.token == .right_brace
	use := if keep { ValueUse.optional_fallback } else { .unwrap }
	l.value_steps << use
	return Operand{ node: operand }
}

fn (mut l BodyLowering) closure(node Element, outer ScopeId) ?ValueOrigin {
	function := Function.cast(node)?
	block := node.lookup(.block)?
	signature_scope := l.scope(outer)
	l.parameters(node, signature_scope)
	scope := l.scope(signature_scope, node)
	l.capture_list(node, outer, scope)
	l.arguments(function, signature_scope, scope)
	signature := BodyFrame{
		scope: signature_scope
		walk:  node.prefix(.block)
	}
	body := BodyFrame.region(block, scope)
	l.frames << body
	l.frames << signature
	result := l.result_type(ResultSlot{0, 1}, scope)?
	if result !is ValueOrigin { return none }
	return l.project(result, .function)
}

fn (mut l BodyLowering) capture_list(node Element,
	parent ScopeId, scope ScopeId) {
	captures := node.lookup(.closure_bindings) or { return }
	for binding in Children.new[Binding](captures) {
		token := binding.token
		spelling := token.borrowed_text()
		if Identifier.unescape(spelling) == '_' { continue }
		use := ReferenceUse{ kind: .capture }
		id := l.path_part(token, parent, use)
		name := l.references[id.index].name
		l.locals << Local{name, scope, id.index + 1, .capture, binding.mutable}
	}
}

fn (mut l BodyLowering) lambda(node Element, parent ScopeId) {
	mut children := node.children()
	parameters := children.seek(.lambda_parameters) or { return }
	scope := l.scope(parent, node)
	for name in Binding.names(parameters) {
		l.binding(name, .parameter, scope)
	}
	body := children.node() or { return }
	frame := BodyFrame.region(body, scope)
	l.frames << frame
}

fn (mut l BodyLowering) return_value(node Element, scope ScopeId) {
	list := node.lookup(.expression_list) or { return }
	mut values := list.children()
	arity := values.count_nodes(l.control)
	for i in 0 .. arity {
		value := values.node() or { return }
		l.expected_value(value, scope, source: ResultSlot{i, arity})
	}
}

fn (mut l BodyLowering) result_type(slot ResultSlot,
	scope ScopeId) ?TypeSource {
	index := l.scopes[scope.index].function
	if index == 0 { return slot }
	function := l.functions[index - 1]
	if slot.arity != function.parts.len { return none }
	result := function.parts[slot.index]
	typ := ShapedType.lower(result, LayerKind.nominal)?
	return TypeSource(l.type_value(typ, function.scope))
}

fn (mut l BodyLowering) select_arm(node Element, parent ScopeId) {
	block := node.lookup(.block) or { return }
	mut head := node.prefix(.block)
	mut children := node.children()
	first := children.node() or { return }
	scope := l.scope(parent)
	received := if first.kind == .local_declaration {
		initializer := Assignment.cast(first) or { return }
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
	l.frames << body
	l.frames << condition
}

fn (mut l BodyLowering) assembly_operand(node Element, scope ScopeId) {
	mut values := node.after(.left_paren) or { return }
	expression := values.node() or { return }
	l.frames << BodyFrame.region(expression, scope)
}

fn (mut l BodyLowering) reflection_loop(node Element, parent ScopeId) {
	if l.check_types { return }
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
	l.frames << body
	l.frames << iterable
}

fn (mut l BodyLowering) conditional_regions(node Element, scope ScopeId) {
	mut children := node.children()
	condition := children.node() or { return }
	if l.check_types && condition.kind != .type_test_expression { return }
	frame := BodyFrame{ scope: scope, walk: children }
	l.frames << frame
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
		l.frames << BodyFrame.region(value, scope)
		return
	}
	if word !in ['select', 'delete'] {
		role := sql_reference_roles[word] or { return }
		frame := BodyFrame{ scope: scope, action: role, walk: children }
		l.frames << frame
		return
	}
	start := l.frames.len
	for {
		child := children.seek(.sql_clause) or { break }
		l.frames << BodyFrame.region(child, scope)
	}
	l.frames[start..].reverse_in_place()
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
		use := l.direct_member(id, kind, .reference)
		id = l.path_part(token, scope, use)
	}
}

fn (mut l BodyLowering) path(path NamePath, scope ScopeId,
	kind ReferenceKind) ReferenceId {
	root := ReferenceUse{ kind: kind }
	mut receiver := l.path_part(path.root, scope, root)
	for name in path.members {
		use := l.direct_member(receiver, kind, .path)
		receiver = l.path_part(name, scope, use)
	}
	return receiver
}

fn (mut l BodyLowering) direct_member(id ReferenceId, kind ReferenceKind,
	source OperandKind) ReferenceUse {
	l.required.include(id)
	return ReferenceUse{id.index, source, kind}
}

fn (mut l BodyLowering) member(kind ReferenceKind,
	expected ExpectedType) ReferenceUse {
	operand := expected.source
	if expected.elements == 0 && operand is ValueOrigin {
		if id := operand.direct_reference() {
			return l.direct_member(id, kind, .reference)
		}
	}
	if origin := operand.input() { l.required.include(origin.root) }
	slot := l.operands.len
	l.operands << expected
	return ReferenceUse{slot, .stored, kind}
}

fn (mut l BodyLowering) path_part(token Element, scope ScopeId,
	use ReferenceUse) ReferenceId {
	id := ReferenceId{l.references.len}
	mut word := token.borrowed_text()
	if token.token == .dot { word = '' }
	if use.source == .none { word = Identifier.unescape(word) }
	name := l.names.intern(word)
	l.references << Reference{use, name, scope, none}
	if use.kind != .signature_type {
		span := Span{token.start, token.end}
		l.reference_spans << NameSite[ReferenceId]{id, span}
	}
	return id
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
		l.frames << frame
		return
	}
	receiver := l.nominal(head, scope)
	field := children.node() or { return }
	mut tokens := field.children()
	name := tokens.token() or { return }
	valid := name.token.is_word()
	if valid && tokens.token() == none {
		use := l.direct_member(receiver, .layout_field, .reference)
		l.path_part(name, scope, use)
	}
}

fn (mut l BodyLowering) nominal(head NominalHead, scope ScopeId) ReferenceId {
	receiver := l.path(head.path, scope, .type_name)
	walk := head.arguments or { return receiver }
	l.specialize(receiver, walk)
	frame := BodyFrame{ReferenceKind.type_name, scope, walk}
	l.frames << frame
	return receiver
}

fn (mut l BodyLowering) specialize(id ReferenceId, arguments Walk) {
	actual := TypeArguments.read(arguments) or { TypeArguments{} }
	l.applications.append(id, actual)
}

fn (mut l BodyLowering) type_scope(node Element, parent ScopeId) {
	named := node.kind !in [.struct_type, .union_type]
	if named { l.declarations(node, .type_name, parent, none) }
	scope := l.scope(parent, node)
	if named { l.parameters(node, scope) }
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
	if param := receiver { types << l.parameter_type(param, signature) }
	for param in parameters { types << l.parameter_type(param, signature) }
	mut slot := 0
	if param := receiver {
		l.declarations(param.syntax, .receiver, scope, types[slot])
		slot++
	}
	for param in parameters {
		l.declarations(param.syntax, .parameter, scope, types[slot])
		slot++
	}
}

fn (mut l BodyLowering) parameter_type(parameter Parameter,
	scope ScopeId) ?ValueOrigin {
	typ := ShapedType.lower(parameter.typ()?, LayerKind.nominal)?
	return l.type_value(typ, scope)
}
