module resolve

import modules.hir {
	ArgumentSource,
	ItemId,
	ReferenceId,
	TypeHint,
	TypeName,
	TypeArguments,
}

struct Substitution {
	owner ItemId
	types []?ValueType
}

struct TypePair {
	left  ValueType
	right ValueType
}

fn (v ValueType) same(other ValueType) bool {
	mut pairs := [TypePair{v, other}]
	for pairs.len > 0 {
		pair := pairs.pop()
		if !pair.matches(mut pairs) { return false }
	}
	return true
}

fn (p TypePair) matches(mut nested []TypePair) bool {
	a, b := p.left, p.right
	if a.head != b.head { return false }
	shape := a.shape.strip(b.shape) or { return false }
	if shape.head() != .nominal { return false }
	left := a.arguments or { return b.arguments == none }
	right := b.arguments or { return false }
	if voidptr(left) == voidptr(right) { return true }
	if left.owner != right.owner { return false }
	if left.types.len != right.types.len { return false }
	for slot, entry in left.types {
		first := entry or { return false }
		second := right.types[slot] or { return false }
		nested << TypePair{first, second}
	}
	return true
}

fn (w &World) substitution(owner ItemId, types []?ValueType) ?&Substitution {
	index := w.scope(owner.file)?.index
	parameters := index.item(owner)?.parameters?
	if parameters.names.len != types.len || types.len == 0 { return none }
	return &Substitution{owner, types}
}

struct TypeEnvironment {
	world        &World
	context      TypeContext
	substitution ?&Substitution
	site         ?LexicalSite
}

struct LexicalSite {
	body &hir.Body
	id   hir.ReferenceId
}

fn (e TypeEnvironment) instantiate(hint TypeHint) ?ValueType {
	value := e.resolve(hint.TypeName)?
	if hint.arguments.terms.len == 0 { return value }
	return e.apply(value, e.arguments(hint.arguments))
}

fn (e TypeEnvironment) apply(value ?ValueType, types []?ValueType) ?ValueType {
	head := value?
	args := e.world.substitution(head.nominal()?.owner, types)?
	return ValueType{ ...head, arguments: args }
}

fn (e TypeEnvironment) arguments(arguments TypeArguments) []?ValueType {
	terms := arguments.terms
	mut end := terms.len
	mut values := []?ValueType{len: end, init: none}
	for i := terms.len - 1; i >= 0; i-- {
		term := terms[i]
		values[i] = e.resolve(term.TypeName)
		if term.arity == 0 { continue }
		start := end - term.arity
		values[i] = e.apply(values[i], values[start..end])
		end = start
	}
	return values[..end]
}

fn (e TypeEnvironment) resolve(name TypeName) ?ValueType {
	key := if name.qualifier == '' { name.name } else { name.qualifier }
	if site := e.site {
		if site.body.visible(site.id, key) != none { return none }
	}
	if name.qualifier == '' && hir.is_builtin_type(key) {
		return ValueType{ head: key, shape: name.shape }
	}
	if param := e.context.parameter(key) {
		if name.qualifier != '' { return none }
		args := e.substitution?
		if args.owner != param.owner { return none }
		value := args.types[param.slot] or { return none }
		return ValueType{ ...value, shape: name.shape.wrapping(value.shape) }
	}
	definition := e.world.resolve_type(e.context, name)?
	return ValueType{ head: Nominal.from(definition)?, shape: name.shape }
}

fn (b &BodyBinder) inferred(id ReferenceId, owner ItemId) ?&Substitution {
	index := b.world.scope(owner.file)?.index
	item := index.item(owner)?
	params := item.parameters?
	if params.names.len == 0 { return none }
	sources := b.body.call_arguments(id)
	if sources.len == 0 { return none }
	context := TypeContext.from(index, owner)?
	mut inference := CallInference{
		env:   TypeEnvironment{ world: b.world, context: context }
		names: params.names
		types: []?ValueType{len: params.names.len, init: none}
	}
	for slot, entry in item.formals {
		formal := entry or { continue }
		if !inference.mentions(formal) { continue }
		source := sources[slot] or { return none }
		if source is hir.ArgumentKind && source == .contextual { continue }
		value := b.argument_value(id, source)?
		inference.unify(formal, value)?
	}
	return &Substitution{owner, inference.types}
}

fn (b &BodyBinder) argument_value(id ReferenceId, source ArgumentSource) ?ValueType {
	if source is &TypeHint {
		return b.type_environment(id)?.instantiate(*source)
	}
	if source !is string { return none }
	entry := b.body.visible(id, source)?
	binding := b.body.binding(id, entry)?
	origin := b.body.types.get(b.body.original(binding)?)?
	return b.instance(origin)
}

struct CallInference {
	env   TypeEnvironment
	names []string
mut:
	types []?ValueType
}

fn (i &CallInference) mentions(pattern &TypeHint) bool {
	if pattern.qualifier == '' && pattern.name in i.names { return true }
	for term in pattern.arguments.terms {
		if term.qualifier == '' && term.name in i.names { return true }
	}
	return false
}

fn (mut i CallInference) unify(pattern &TypeHint, value ValueType) ? {
	terms := pattern.arguments.terms
	mut pending := []?ValueType{cap: terms.len}
	head := hir.TypeArgument{pattern.TypeName, pattern.arguments.arity}
	i.match_term(head, value, mut pending)?
	for slot, term in terms {
		child := pending[slot]
		i.match_term(term, child?, mut pending)?
	}
}

fn (mut i CallInference) match_term(term hir.TypeArgument, value ValueType,
	mut pending []?ValueType) ? {
	shape := value.shape.strip(term.shape)?
	unqualified := term.qualifier == ''
	parameter := if unqualified { i.names.index(term.name) } else { -1 }
	if parameter < 0 {
		if shape.head() != .nominal { return none }
		expected := i.env.resolve(term.TypeName)?
		if expected.head != value.head { return none }
		if term.arity == 0 { return }
		children := value.arguments?
		if term.arity != children.types.len { return none }
		pending << children.types
		return
	}
	if term.arity != 0 { return none }
	actual := ValueType{ ...value, shape: shape }
	known := i.types[parameter] or {
		i.types[parameter] = actual
		return
	}
	if !known.same(actual) { return none }
}
