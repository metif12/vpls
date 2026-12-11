module resolve

import modules.hir {
	TypeClass,
	ItemId,
	ReferenceId,
	TypeHint,
	TypeName,
	TypeArguments,
}

struct TypeBindings {
mut:
	types []?ValueType
	names []string
}

@[noinit]
pub struct Substitution {
	TypeBindings
	owner ItemId
}

pub fn (s &Substitution) extent() ?int {
	if s.types.len == 0 { return none }
	mut size := 0
	mut pending := []&Substitution{}
	for {
		args := if pending.len == 0 { s } else { pending.pop() }
		for entry in args.types {
			value := entry?
			if value.head is hir.SymbolId { return none }
			size += 1 + value.shape.depth()?
			if nested := value.arguments { pending << nested }
		}
		if pending.len == 0 { break }
	}
	return size
}

pub fn (s &Substitution) same(other &Substitution) bool {
	if s.owner != other.owner { return false }
	if s.types.len != other.types.len { return false }
	for i, entry in s.types {
		left := entry or { return false }
		right := other.types[i] or { return false }
		if !left.same(right) { return false }
	}
	return true
}

struct TypePair {
	left  ValueType
	right ValueType
}

fn (v ValueType) same(other ValueType) bool {
	mut pairs := []TypePair{}
	mut pair := TypePair{v, other}
	for pair.matches(mut pairs) {
		if pairs.len == 0 { return true }
		pair = pairs.pop()
	}
	return false
}

fn (p TypePair) matches(mut nested []TypePair) bool {
	a, b := p.left, p.right
	if a.head != b.head { return false }
	shape := a.shape.strip(b.shape) or { return false }
	if !shape.known || shape.remainder.head() != .nominal { return false }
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

struct TypeEnvironment {
	world        &World
	context      TypeContext
	substitution ?&Substitution
	site         ?ReferenceCursor
	mode         BoundCheck
}

fn (w &World) type_scope(owner ItemId, args ?&Substitution,
	mode BoundCheck) ?TypeEnvironment {
	index := w.scope(owner.file)?.index
	ctx := TypeContext.from(index, owner)?
	return TypeEnvironment{
		world:        w
		context:      ctx
		substitution: args
		mode:         mode
	}
}

fn (e TypeEnvironment) instantiate(hint TypeHint) ?ValueType {
	value := e.resolve(hint.TypeName)?
	if hint.arguments.terms.len == 0 { return value }
	return e.apply(value, e.arguments(hint.arguments))
}

fn (e TypeEnvironment) apply(value ?ValueType, types []?ValueType) ?ValueType {
	head := value?
	owner := head.nominal()?.owner
	env := e.world.type_scope(owner, none, e.mode)?
	params := env.context.item().parameters?
	if types.len == 0 || params.names.len != types.len { return none }
	bindings := TypeBindings{types, params.names}
	checked := env.substitute(bindings, params)?
	return ValueType{ ...head, arguments: checked }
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
		local := site.body.names_at(site.id).visible(key)
		if local != none { return site.parameter(local, name, e) }
	}
	if name.qualifier == '' && TypeClass.builtin(key) != none {
		return ValueType{ head: key, shape: name.shape }
	}
	if args := e.substitution {
		owner := e.context.index.id(e.context.slot)
		local := name.qualifier == '' && owner == args.owner
		slot := if local { args.names.index(key) } else { -1 }
		if slot >= 0 { return args.apply(slot, name.shape) }
	}
	if param := e.context.parameter(key) {
		args := e.substitution?
		if name.qualifier != '' || args.owner != param.owner { return none }
		return args.apply(param.slot, name.shape)
	}
	definition := e.world.type_name(e.context, name)
	if definition !is Definition { return none }
	return ValueType{ head: Nominal.from(definition)?, shape: name.shape }
}

fn (s &Substitution) apply(slot int, shape hir.TypeShape) ?ValueType {
	value := s.types[slot] or { return none }
	return ValueType{ ...value, shape: shape.wrapping(value.shape) }
}

fn (b &BodyBinder) callable(id ReferenceId, target BoundDefinition) ?MemberReceiver {
	owner := target.id.owner
	mut unbound := false
	if target.kind == .method {
		receiver := b.member_receiver(b.body.reference(id))?
		unbound = receiver is TypeReceiver
	}
	index := b.world.scope(owner.file)?.index
	item := index.item(owner)?
	diverges := item.modifiers.has(.no_return)
	call := Callable{owner, target.arguments, unbound, diverges}
	params := item.parameters?
	explicit := b.body.applications.get(id)
	if params.names.len == 0 && explicit == none {
		return MemberReceiver(call)
	}
	context := TypeContext.from(index, owner)?
	env := TypeEnvironment{ world: b.world, context: context, mode: .partial }
	mut inference := CallInference.start(env, params, target.arguments)
	if inputs := explicit {
		actual := b.type_environment(id)?.arguments(inputs)
		inference.pin(actual)?
	} else {
		b.infer_actuals(id, call, mut inference)?
	}
	args := env.substitute(inference.bindings, params)?
	return MemberReceiver(Callable{ ...call, arguments: args })
}

fn (b &BodyBinder) infer_actuals(id ReferenceId, call Callable,
	mut inference CallInference) ? {
	formula := b.body.actuals.get(id) or { return }
	values := b.body.arguments(formula.range)
	query := &b.values
	mut args := CallEvidence{ sources: values }
	if query is &ReceiverQuery && query.focus == ?ReferenceId(id) {
		args.edit = query.edit
	}
	item := inference.env.context.item()
	start := int(call.unbound)
	for i, entry in item.formals {
		at := i + start
		if at >= args.sources.len { break }
		formal := entry.typ or { continue }
		if !inference.mentions(formal) { continue }
		tail := i + 1 == item.formals.len && entry.passing == .variadic
		end := if tail { args.sources.len } else { at + 1 }
		for slot in at .. end {
			if b.world.control.checkpoint(slot) { return none }
			source := args.at(slot) or { continue }
			value := b.instance(source) or { continue }
			inference.unify(formal, value)?
		}
	}
}

fn (b &BodyBinder) mapped_type(id ReferenceId, base ValueType) ?ValueType {
	inputs := b.body.actuals.get(id)?
	args := b.body.arguments(inputs.range)
	if args.len != 1 { return none }
	source := args[0]
	if source !is hir.ValueOrigin { return none }
	mut item := b.projected(source)?
	if item is Callable || item is TypedCall {
		item = b.project(item, .call)?
	}
	if item !is ValueType { return none }
	shape := base.shape.map_elements(item.shape)
	return ValueType{ ...item, shape: shape }
}

fn (b &BodyBinder) compute(formula hir.Formula) ?MemberReceiver {
	inputs := b.body.arguments(formula.range)
	op := formula.op
	if op is hir.ResultSlot {
		source := inputs[0]
		if source !is hir.ValueOrigin { return none }
		results := b.projected(source)?
		if results !is CallResults { return none }
		tuple := results as CallResults
		if tuple.layer != .nominal { return none }
		hint := tuple.types.at(op)?
		return MemberReceiver(tuple.env.instantiate(hint)?)
	}
	choice := op is hir.Operator && op == .choice
	mut head := ?MemberReceiver(none)
	mut complete := true
	for slot, input in inputs {
		if b.world.control.checkpoint(slot) { return none }
		if input !is hir.ValueOrigin { return none }
		value := b.projected(input) or {
			complete = false
			continue
		}
		if value is hir.Never && choice { continue }
		if value !is ValueType && value !is CallResults { return none }
		first := head or {
			head = value
			continue
		}
		if !first.agrees(value) { return none }
	}
	if !complete { return none }
	if choice { return head or { MemberReceiver(hir.Never{}) } }
	value := head?
	if value !is ValueType { return none }
	return MemberReceiver(value.operation(op, inputs.len)?)
}

fn (r MemberReceiver) agrees(other MemberReceiver) bool {
	return match r {
		ValueType { other is ValueType && r.same(other) }
		CallResults { other is CallResults && r.same(other) }
		else { false }
	}
}

fn (first ValueType) operation(op hir.Operation, arity int) ?ValueType {
	if op is hir.TypeLayer {
		return ValueType{ ...first, shape: first.shape.prepend(op, 1) }
	}
	operator := op as hir.Operator
	if arity != 2 || first.shape.head() != .nominal { return none }
	name := first.head
	if name !is string { return none }
	kind := TypeClass.builtin(name) or { return none }
	number := kind in [.integer, .floating]
	valid := match operator {
		.add { number || kind == .text }
		.arithmetic { number }
		.integral { kind == .integer }
		else { false }
	}
	return if valid { first } else { none }
}

enum TypeMatch as u8 {
	mismatch
	pattern
	exact
	unknown
}

struct CallInference {
	env    TypeEnvironment
	params &hir.TypeParameters
mut:
	bindings TypeBindings
}

fn CallInference.start(env TypeEnvironment, params &hir.TypeParameters,
	receiver ?&Substitution) CallInference {
	if seed := receiver {
		bindings := TypeBindings{seed.types.clone(), seed.names}
		return CallInference{env, params, bindings}
	}
	types := []?ValueType{len: params.names.len, init: none}
	return CallInference{env, params, TypeBindings{types, params.names}}
}

fn (mut i CallInference) pin(actual []?ValueType) ? {
	if actual.len == 0 { return none }
	declared := i.params.names.len
	mut at := 0
	for slot in 0 .. declared {
		known := i.bindings.types[slot]
		if known != none && actual.len != declared { continue }
		value := actual[at] or { return none }
		if known != none && !known.same(value) { return none }
		i.bindings.types[slot] = value
		at++
	}
	if at != actual.len { return none }
}

fn (i &CallInference) mentions(pattern &TypeHint) bool {
	names := i.bindings.names
	if pattern.qualifier == '' && pattern.name in names { return true }
	for term in pattern.arguments.terms {
		if term.qualifier == '' && term.name in names { return true }
	}
	return false
}

fn (mut i CallInference) unify(pattern &TypeHint, value ValueType) ? {
	head := hir.TypeArgument{pattern.TypeName, pattern.arguments.arity}
	mut roots := []?ValueType{cap: head.arity}
	fit := i.match_term(head, value, mut roots)
	if fit !in [.pattern, .exact] { return none }
	nested := i.match_arguments(pattern.arguments, roots)
	if nested !in [.pattern, .exact] { return none }
}

fn (mut i CallInference) match_arguments(pattern &TypeArguments,
	roots []?ValueType) TypeMatch {
	if pattern.arity != roots.len { return .mismatch }
	mut pending := []?ValueType{cap: pattern.terms.len - roots.len}
	mut rank := TypeMatch.exact
	for slot, term in pattern.terms {
		offset := slot - roots.len
		entry := if offset < 0 { roots[slot] } else { pending[offset] }
		end := pending.len + term.arity
		fit := i.match_term(term, entry, mut pending)
		if fit == .mismatch { return .mismatch }
		if fit == .unknown || rank == .exact { rank = fit }
		for pending.len < end { pending << none }
	}
	return rank
}

fn (mut i CallInference) parameter(term hir.TypeArgument) int {
	if term.qualifier != '' { return -1 }
	name := term.name
	slot := i.bindings.names.index(name)
	if slot >= 0 || i.env.mode != .receiver { return slot }
	if term.arity != 0 || name.len != 1 || !name[0].is_capital() { return -1 }
	file := i.env.context.index.file
	if i.env.world.lookup(file, name) != missing_name { return -1 }
	if i.env.world.unqualified(file, name) is Definition { return -1 }
	if i.bindings.names.len == i.params.names.len {
		i.bindings.names = i.bindings.names.clone()
	}
	i.bindings.names << name
	i.bindings.types << none
	return i.bindings.types.len - 1
}

fn (mut i CallInference) match_term(term hir.TypeArgument, input ?ValueType,
	mut children []?ValueType) TypeMatch {
	value := input or { return .unknown }
	shape := value.shape.strip(term.shape) or { return .mismatch }
	slot := i.parameter(term)
	if slot < 0 {
		if shape.remainder.head() != .nominal { return .mismatch }
		expected := i.env.resolve(term.TypeName) or { return .unknown }
		if expected.head != value.head { return .mismatch }
		if !shape.known { return .unknown }
		if term.arity == 0 { return .exact }
		args := value.arguments or { return .unknown }
		if term.arity != args.types.len { return .mismatch }
		children << args.types
		return .exact
	}
	if term.arity != 0 { return .mismatch }
	if !shape.known { return .unknown }
	actual := ValueType{ ...value, shape: shape.remainder }
	known := i.bindings.types[slot] or {
		i.bindings.types[slot] = actual
		return .pattern
	}
	return if known.same(actual) { .pattern } else { .mismatch }
}
