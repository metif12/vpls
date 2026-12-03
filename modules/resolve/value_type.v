module resolve

import strings
import modules.hir {
	TypeClass,
	Region,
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

struct Callable {
	owner     ItemId
	arguments ?&Substitution
	unbound   bool
}

fn (c Callable) formal(item &hir.Item, slot int) ?hir.Formal {
	if c.unbound && slot == 0 {
		method := item.method?
		return hir.Formal{&method.receiver, method.passing}
	}
	return item.formals[slot - int(c.unbound)] or { none }
}

struct VariantConstructor {
	Callable
}

type MemberReceiver = Callable | ValueType | TypeReceiver | VariantConstructor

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

fn (n Nominal) alias_owner() ?ItemId {
	return if n.kind == .alias { n.owner } else { none }
}

struct TypeParameter {
	owner ItemId
	slot  int
}

type TypeHead = Nominal | TypeParameter | string

@[noinit]
struct ValueType {
	head      TypeHead  @[required]
	shape     TypeShape @[required]
	arguments ?&Substitution
}

fn ValueType.literal(literal hir.Literal) ValueType {
	name := match literal {
		.integer { 'int' }
		.floating { 'f64' }
		.boolean { 'bool' }
		.text { 'string' }
		.rune_value { 'rune' }
		.c_string { 'u8' }
	}
	if literal == .c_string {
		return ValueType{ head: name, shape: hir.reference_shape }
	}
	return ValueType{ head: name, shape: hir.nominal_shape }
}

fn (t ValueType) nominal() ?Nominal {
	head := t.head
	if head is Nominal { return head }
	return none
}

fn (t ValueType) project(use ValueUse) ?ValueType {
	return ValueType{ ...t, shape: t.shape.project(use)? }
}

struct TypeFact {
	value ?ValueType
mut:
	alias AliasState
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
	} else {
		w.declared_type(index, owner, item.typ?, none)
	}
	if w.control.checkpoint(0) { return none }
	fact := &TypeFact{ value: value }
	facts.types[item] = fact
	return fact
}

fn (w &World) declared_type(index &Index, owner ItemId,
	hint TypeHint, args ?&Substitution) ?ValueType {
	context := TypeContext.from(index, owner)?
	item := index.item(owner)?
	if item.kind == .type_declaration && context.nearest >= 0 {
		return none
	}
	env := TypeEnvironment{ world: w, context: context, substitution: args }
	return env.instantiate(hint)
}

fn (w &World) value_type(owner ItemId, env ?&Substitution) ?ValueType {
	if env == none { return w.type_fact(owner)?.value }
	index := w.scope(owner.file)?.index
	hint := index.item(owner)?.typ?
	return w.declared_type(index, owner, hint, env)
}

fn (w &World) type_name(context TypeContext, hint TypeName) Resolution {
	file := context.index.file
	alias := hint.qualifier
	if alias == '' {
		if context.parameter(hint.name) != none { return incomplete_scope }
		return w.unqualified(file, hint.name)
	}
	if !w.has_namespace(context, alias) { return incomplete_scope }
	return w.qualified(file, alias, hint.name)
}

fn (w &World) has_namespace(context TypeContext, alias string) bool {
	if alias in ['C', 'JS', '_'] { return false }
	if !context.index.surface.has_namespace(alias) { return false }
	if context.parameter(alias) != none { return false }
	return w.lookup(context.index.file, alias) == missing_name
}

pub struct TypeLabels {
pub:
	world &World @[required]
	index &Index @[required]
mut:
	names map[&hir.Item]string
}

fn (s &TypeLabels) spelling(owner ItemId, name string) ?string {
	w := s.world
	file := s.index.file
	plain := w.unqualified(file, name)
	if plain is Definition && plain.id.owner == owner { return name }
	for edge in s.index.surface.imports {
		if w.lookup(file, edge.alias) != missing_name { continue }
		found := w.qualified(file, edge.alias, name)
		if found !is Definition { continue }
		target := found as Definition
		if target.id.owner == owner { return edge.alias + '.' + name }
	}
	return none
}

pub fn (mut labels TypeLabels) collect(source &SourceBindings,
	range hir.Span, mut out []hir.Inlay) ! {
	control := source.world.control
	for slot, entry in source.inferred {
		if control.checkpoint(slot) { return error('request cancelled') }
		body := entry.body
		kind := body.local(entry.id).kind
		if kind !in [.variable, .pattern, .guard] { continue }
		site := body.local_sites.selection(entry.id) or { continue }
		if site.end < range.start || site.end >= range.end { continue }
		label := labels.format(entry.typ) or { continue }
		out << hir.Inlay{site.end, label, .type_name}
	}
}

fn (mut labels TypeLabels) head(typ ValueType) ?string {
	head := typ.head
	if head is string { return typ.shape.label(head) }
	if head is TypeParameter {
		index := labels.world.scope(head.owner.file)?.index
		params := index.item(head.owner)?.parameters?
		return typ.shape.label(params.names[head.slot])
	}
	nominal := head as Nominal
	index := labels.world.scope(nominal.owner.file)?.index
	item := index.item(nominal.owner)?
	if typ.arguments == none && item.parameters?.names.len > 0 { return none }
	name := labels.names[item] or {
		spelling := labels.spelling(nominal.owner, item.names[0])?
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
		module_id := w.slots[context.index.file].module
		name := Identifier.unescape(spelling)
		found := w.imported(module_id, edge.path, name)
		if found is Definition { return found.id }
		if found == missing_name && edge.complete && !edge.conditional {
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
	return bound.world.nominal_target(typ.nominal()?.owner)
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
		return TypeDestination(w.nominal_target(parent)?)
	}
	match item.kind {
		.foreign_struct, .foreign_union { return target }
		.function_declaration, .foreign_function { return none }
		.interface_method { return none }
		else {}
	}
	typ := w.value_type(symbol.owner, none) or {
		if item.kind != .field_declaration || item.typ == none { return none }
		return BodyType.field
	}
	return TypeDestination(w.nominal_target(typ.nominal()?.owner)?)
}

pub fn (w &World) nominal_target(owner ItemId) ?DefinitionTarget {
	file := w.scope(owner.file)?
	return file.index.declaration_target(owner)
}
