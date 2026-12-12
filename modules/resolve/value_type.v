module resolve

import strings
import modules.hir {
	ConstantType,
	EnumMembers,
	Literal,
	TypeClass,
	Region,
	ResultTypes,
	Index,
	ItemId,
	SymbolId,
	TypeHint,
	TypeName,
	TypeShape,
	HeaderReference,
	ValueUse,
	DefinitionLink,
	DefinitionTarget,
}
import modules.lexer { Identifier }
import modules.vfs { FileId }
import modules.syntax { Kind }
import modules.ast { DeclarationKind }

enum NominalKind as u8 {
	aggregate
	sum_type
	alias
	enumeration
	interface_type
}

fn NominalKind.owner(kind Kind) ?NominalKind {
	if kind in [.foreign_struct, .foreign_union] { return none }
	return NominalKind.from(DeclarationKind.from(kind)?)
}

fn NominalKind.from(declaration DeclarationKind) ?NominalKind {
	return match declaration {
		.structure, .union_type { NominalKind.aggregate }
		.type_alias { NominalKind.alias }
		.enumeration { NominalKind.enumeration }
		.sum_type { NominalKind.sum_type }
		.interface_type { NominalKind.interface_type }
		else { return none }
	}
}

struct TypeReceiver {
	ValueType
}

@[noinit]
pub struct Callable {
pub:
	owner     ItemId
	arguments ?&Substitution
	unbound   bool
	diverges  bool
}

struct Parameters {
	TypeEnvironment
	unbound bool
}

fn (c Callable) parameters(world &World) ?Parameters {
	env := world.type_scope(c.owner, c.arguments, .instance)?
	return Parameters{env, c.unbound}
}

fn (p Parameters) at(slot int) ?hir.Formal {
	item := p.context.item()
	if p.unbound && slot == 0 {
		method := item.method?
		return hir.Formal{&method.receiver, method.passing}
	}
	return item.formal_at(slot - int(p.unbound))
}

fn (p Parameters) type_at(slot int) ?ValueType {
	formal := p.at(slot)?
	return p.instantiate(formal.typ?)
}

struct VariantConstructor {
	Callable
}

enum CallInput as u8 {
	unknown
	empty
	value
	predicate
	comparison
	integer
}

struct TypedCall {
	result ?ValueType
	method ?Callable
	input  CallInput
}

struct CallResults {
	env   TypeEnvironment
	types &hir.ResultTypes
	layer hir.LayerKind
}

fn (c Callable) result(world &World) ?MemberReceiver {
	if c.diverges { return MemberReceiver(hir.Never{}) }
	args := c.arguments
	if args != none && args.types.any(it == none) { return none }
	if typ := world.value_type(c.owner, args) { return MemberReceiver(typ) }
	env := world.type_scope(c.owner, args, .instance)?
	types := env.context.item().typ[ResultTypes]()?
	return MemberReceiver(CallResults{env, types, types.layer})
}

fn (r CallResults) same(other CallResults) bool {
	arity := r.types.parts.len
	if r.layer != other.layer || arity != other.types.parts.len { return false }
	plain := r.env.substitution == none && other.env.substitution == none
	if plain && voidptr(r.types) == voidptr(other.types) { return true }
	for i, part in r.types.parts {
		if r.env.world.control.checkpoint(i) { return false }
		actual := other.types.parts[i]
		r.env.check_hint(part, other.env, actual) or { return false }
	}
	return true
}

type MemberReceiver = Callable
	| TypedCall
	| CallResults
	| ValueType
	| TypeReceiver
	| VariantConstructor
	| hir.Never

fn (r MemberReceiver) callable() ?Callable {
	return match r {
		Callable { r }
		TypedCall { r.method }
		else { none }
	}
}

@[noinit]
struct Nominal {
	owner ItemId      @[required]
	kind  NominalKind @[required]
}

fn Nominal.from(definition Definition) ?Nominal {
	kind := NominalKind.from(definition.kind)?
	return Nominal{definition.id.owner, kind}
}

fn (n Nominal) value() ValueType {
	return ValueType{ head: n, shape: hir.nominal_shape }
}

fn (head TypeHead) alias_owner() ?ItemId {
	if head !is Nominal { return none }
	return if head.kind == .alias { head.owner } else { none }
}

type TypeHead = Nominal | hir.SymbolId | string

@[noinit]
struct ValueType {
	head      TypeHead  @[required]
	shape     TypeShape @[required]
	arguments ?&Substitution
}

fn ValueType.parameter(symbol SymbolId, shape TypeShape,
	args ?&Substitution) ?ValueType {
	parameter := ValueType{ head: symbol, shape: shape }
	bound := args or { return parameter }
	if bound.owner != symbol.owner { return parameter }
	return bound.apply(symbol.slot, shape)
}

fn ValueType.literal(literal Literal) ValueType {
	typ := literal.builtin()
	return ValueType{ head: typ.name, shape: typ.shape }
}

fn (head TypeHead) symbol() ?SymbolId {
	return match head {
		Nominal { head.owner.symbol() }
		SymbolId { head }
		string { none }
	}
}

fn (typ ValueType) value_class() TypeClass {
	layer := typ.shape.head()
	match layer {
		.array { return .array }
		.fixed_array { return .fixed_array }
		.map { return .map }
		.optional { return .optional }
		.nominal {}
		else { return .opaque }
	}
	head := typ.head
	if head is string {
		kind := TypeClass.builtin(head) or { return .opaque }
		return if kind == .character { TypeClass.integer } else { kind }
	}
	if head !is Nominal { return .opaque }
	return match head.kind {
		.aggregate { TypeClass.aggregate }
		.enumeration { .enumeration }
		else { .opaque }
	}
}

fn (t ValueType) nominal() ?Nominal {
	head := t.head
	if head is Nominal { return head }
	return none
}

fn (t ValueType) project(use ValueUse) ?ValueType {
	return ValueType{ ...t, shape: t.shape.project(use)? }
}

@[heap]
struct TypeFact {
	value ?ValueType
mut:
	alias AliasTarget = unchecked_alias
}

fn (w &World) type_fact(owner ItemId) ?&TypeFact {
	file := w.scope(owner.file)?
	index := file.index
	item := index.item(owner)?
	mut facts := w.facts
	if known := facts.types[item] { return known }
	value := if item.kind == .enum_variant {
		nominal := Nominal{index.id(item.parent), .enumeration}
		?ValueType(nominal.value())
	} else if init := item.typ[ConstantType]() {
		file.constant_type(owner, init)
	} else {
		hint := item.typ[TypeHint]()?
		w.declared_type(index, owner, hint, none)
	}
	if w.control.checkpoint(0) { return none }
	fact := &TypeFact{ value: value }
	facts.types[item] = fact
	return fact
}

fn (s FileScope) constant_type(id ItemId, init &ConstantType) ?ValueType {
	head := init.head
	typ := match head {
		Literal { ValueType.literal(head) }
		TypeHint {
			env := s.world.type_scope(id, none, .instance)?
			value := env.instantiate(head)?
			if !s.world.constructible(value) { return none }
			value
		}
		EnumMembers {
			env := s.world.type_scope(id, none, .instance)?
			value := env.resolve(head.owner)?
			members := s.members(TypeReceiver{value}, .value)?
			members.enum_type(head)?
		}
	}
	return ValueType{ ...typ, shape: init.shape.wrapping(typ.shape) }
}

fn (w &World) declared_type(index &Index, owner ItemId,
	hint TypeHint, args ?&Substitution) ?ValueType {
	context := TypeContext.from(index, owner)?
	item := index.item(owner)?
	if item.kind == .type_declaration && context.nearest != none {
		return none
	}
	env := TypeEnvironment{ world: w, context: context, substitution: args }
	return env.instantiate(hint)
}

fn (w &World) value_type(owner ItemId, env ?&Substitution) ?ValueType {
	if env == none { return w.type_fact(owner)?.value }
	index := w.scope(owner.file)?.index
	hint := index.item(owner)?.typ[TypeHint]()?
	return w.declared_type(index, owner, hint, env)
}

fn (w &World) type_name(context TypeContext, hint TypeName) Resolution {
	file := w.scope(context.index.file) or { return incomplete_scope }
	alias := hint.qualifier
	if alias == '' {
		if context.parameter(hint.name) != none { return incomplete_scope }
		return file.unqualified(hint.name)
	}
	target := file.namespace(alias, context) or { return incomplete_scope }
	return target.member(w, hint.name)
}

@[noinit]
pub struct TypeLabels {
	FileScope
mut:
	names map[&hir.Item]string
}

pub fn (w &World) type_labels(file FileId) ?TypeLabels {
	return TypeLabels{ FileScope: w.scope(file)? }
}

fn (s &TypeLabels) spelling(owner ItemId, name string) ?string {
	w := s.world
	file := s.index.file
	plain := s.unqualified(name)
	if plain is Definition && plain.id.owner == owner { return name }
	for edge in s.index.surface.imports {
		found := w.lookup(file, name, edge.alias)
		if found !is Definition { continue }
		target := found as Definition
		if target.id.owner == owner { return edge.alias + '.' + name }
	}
	return none
}

pub struct InferredType {
pub:
	offset int
	label  string
	typ    ?SymbolId
}

pub fn (mut labels TypeLabels) collect[T](source &SourceBindings,
	range hir.Span, mut out []T) ! {
	control := source.world.control
	first := hir.NameSite.first_at(source.inferred, range.start - 1)
	for slot in first .. source.inferred.len {
		control.poll(slot)!
		site := source.inferred[slot]
		offset := site.selection.end
		if offset >= range.end { break }
		local := site.id
		if local.kind !in [.variable, .pattern, .guard] { continue }
		typ := local.typ
		label := labels.format(typ) or { continue }
		out << InferredType{offset, label, typ.head.symbol()}
	}
}

fn (mut labels TypeLabels) head(typ ValueType) ?string {
	head := typ.head
	if head is string { return typ.shape.label(head) }
	symbol := head.symbol()?
	index := labels.world.scope(symbol.owner.file)?.index
	item := index.item(symbol.owner)?
	if symbol.kind == .parameter {
		return typ.shape.label(item.parameters?.names[symbol.slot])
	}
	if typ.arguments == none && item.parameters?.names.len > 0 { return none }
	name := labels.names[item] or {
		spelling := labels.spelling(symbol.owner, item.names[0])?
		labels.names[item] = spelling
		spelling
	}
	return typ.shape.label(name)
}

struct LabelArguments {
	args &Substitution
	slot int
}

fn (mut labels TypeLabels) format(value ValueType) ?string {
	head := labels.head(value)?
	args := value.arguments or { return head }
	mut text := strings.new_builder(head.len + 8)
	text.write_string(head)
	mut pending := [LabelArguments{args, 0}]
	for pending.len > 0 {
		group := pending.pop()
		closed := group.slot == group.args.types.len
		separator := if group.slot == 0 { '[' } else { ', ' }
		text.write_string(if closed { ']' } else { separator })
		if closed { continue }
		entry := group.args.types[group.slot]
		typ := entry?
		text.write_string(labels.head(typ)?)
		pending << LabelArguments{group.args, group.slot + 1}
		nested := typ.arguments or { continue }
		pending << LabelArguments{nested, 0}
	}
	return text.str()
}

pub fn (w &World) header_definition(reference HeaderReference) ?DefinitionLink {
	index := reference.index
	file := w.scope(index.file) or { return none }
	if voidptr(file.index) != voidptr(index) { return none }
	context := TypeContext.from(index, reference.owner)?
	target := w.header_name(context, reference.spelling)?
	return DefinitionLink{reference.range, target}
}

fn (w &World) header_name(context TypeContext,
	spelling string) ?DefinitionTarget {
	binding := w.header_binding(context, spelling)?
	if binding is SymbolId { return w.definition(binding) }
	return none
}

fn (w &World) header_binding(context TypeContext,
	spelling string) ?ReferenceTarget {
	item := context.item()
	if item.kind == .import_declaration {
		edge := item.imported?
		file := w.scope(context.index.file)?
		target := file.module_for(edge)
		if target !is ModuleName { return none }
		name := Identifier.unescape(spelling)
		found := target.member(w, name)
		if found is Definition && found.importable() { return found.id }
		if !edge.complete { return none }
		if found is Definition { return InvalidImport(edge.alias) }
		if found == missing_name {
			return MissingExport{edge.path}
		}
		return none
	}
	hint := TypeName.named(spelling)?
	name := hint.name
	if hint.qualifier == '' {
		if symbol := context.parameter(name) { return symbol }
		if TypeClass.builtin(name) != none { return none }
	}
	found := w.type_name(context, hint)
	if found is Definition {
		if found.is_type() { return found.id }
		return none
	}
	if found != missing_name { return none }
	if hint.qualifier != '' { return MissingExport{hint.qualifier} }
	if context.receiver_parameter(name) { return none }
	return MissingName.type_name
}

pub fn (w &World) definition(symbol SymbolId) ?DefinitionTarget {
	file := w.scope(symbol.owner.file)?
	return file.index.definition(symbol)
}

fn (w &World) source_target(source &Region,
	symbol SymbolId) ?DefinitionTarget {
	if symbol.kind != .local {
		return w.definition(symbol)
	}
	local := source.local(symbol)?
	selection := local.source.local_sites.selection(local.id)?
	return DefinitionTarget{selection, symbol, selection}
}

pub enum BodyType {
	local
	field
}

pub fn (kind BodyType) at(bound &SourceBindings, link DefinitionLink) ?DefinitionTarget {
	if kind == .local { return bound.local_type(link.target) }
	lookup := bound.world.member_at(bound.semantics, link.source.start)?
	owner := link.target.symbol.owner
	typ := bound.world.value_type(owner, lookup.arguments?)?
	return bound.world.definition(typ.head.symbol()?)
}

pub type TypeDestination = BodyType | hir.DefinitionTarget

pub fn (w &World) type_destination(target DefinitionTarget) ?TypeDestination {
	symbol := target.symbol
	if symbol.kind == .local { return BodyType.local }
	if symbol.kind == .parameter { return target }
	file := w.scope(symbol.owner.file)?
	item := file.index.item(symbol.owner)?
	if NominalKind.owner(item.kind) != none { return target }
	if item.kind == .sum_variant {
		parent := file.index.id(item.parent)
		return TypeDestination(w.definition(parent.symbol())?)
	}
	match item.kind {
		.foreign_struct, .foreign_union { return target }
		.function_declaration, .foreign_function { return none }
		.interface_method { return none }
		else {}
	}
	typ := w.value_type(symbol.owner, none) or {
		if item.kind != .field_declaration { return none }
		item.typ[TypeHint]()?
		return BodyType.field
	}
	return TypeDestination(w.definition(typ.head.symbol()?)?)
}
