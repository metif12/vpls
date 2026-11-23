module resolve

import modules.hir {
	Region,
	Index,
	ItemId,
	SymbolId,
	TypeHint,
	TypeShape,
	TypeReference,
	ValueUse,
	DefinitionLink,
	DefinitionTarget,
	Reference,
}
import modules.lexer { Identifier }
import modules.syntax { Kind }
import modules.ast { DeclarationKind }

enum NominalKind as u8 {
	aggregate
	sum_type
	variant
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

enum ReceiverKind as u8 {
	type_name
	instance
	callable
}

@[noinit]
struct MemberReceiver {
	typ  ValueType    @[required]
	kind ReceiverKind @[required]
}

fn (r MemberReceiver) query(caller int, ref Reference) ?MemberQuery {
	instance := r.kind == .instance
	if !instance && r.kind != .type_name { return none }
	value := match true {
		instance { DeclarationKind.field }
		r.typ.nominal.kind == .sum_type { DeclarationKind.variant }
		else { DeclarationKind.enum_member }
	}
	call := if instance { DeclarationKind.method } else { .function }
	labels := ref.kind in [.field, .layout_field]
	if instance && labels { return none }
	if ref.kind == .type_name && value != .variant { return none }
	primary, secondary := match ref.kind {
		.value, .write { value, call }
		.type_name { value, value }
		.callee { call, value }
		.field, .layout_field { DeclarationKind.field, DeclarationKind.field }
		else { return none }
	}
	return MemberQuery{caller, ref.name, ref.kind, primary, secondary, .absent}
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

fn (n Nominal) alias_owner() ?ItemId {
	return if n.kind == .alias { n.owner } else { none }
}

@[noinit]
struct ValueType {
	nominal Nominal   @[required]
	shape   TypeShape @[required]
}

fn (t ValueType) project(use ValueUse) ?ValueType {
	return ValueType{t.nominal, t.shape.project(use)?}
}

fn (w &World) variant_value(owner ItemId) ?MemberReceiver {
	index := w.scope(owner.file)?.index
	item := index.item(owner)?
	payload := item.modifiers.has(.payload)
	nominal := if payload {
		Nominal{owner, .variant}
	} else {
		Nominal{index.id(item.parent), .sum_type}
	}
	kind := if payload { ReceiverKind.callable } else { .instance }
	return MemberReceiver{ValueType{nominal, hir.nominal_shape}, kind}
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
	hint := item.typ?
	value := w.declared_type(index, owner, hint)
	if w.control.checkpoint(0) { return none }
	fact := &TypeFact{ value: value }
	facts.types[item] = fact
	return fact
}

fn (w &World) value_type(owner ItemId) ?ValueType {
	return w.type_fact(owner)?.value
}

fn (w &World) declared_type(index &Index, owner ItemId,
	hint TypeHint) ?ValueType {
	context := TypeContext.from(index, owner)?
	item := index.item(owner)?
	if item.kind == .type_declaration && context.nearest >= 0 {
		return none
	}
	definition := w.resolve_type(context, hint)?
	return ValueType{Nominal.from(definition)?, hint.shape}
}

fn (w &World) resolve_type(context TypeContext, hint TypeHint) ?Definition {
	qualifier := hint.qualifier
	lookup := if qualifier == '' { hint.name } else { qualifier }
	if qualifier in ['C', 'JS'] || context.parameter(lookup) != none {
		return none
	}
	file := context.index.file
	found := if qualifier == '' {
		w.unqualified(file, hint.name)
	} else {
		if w.lookup(file, qualifier) != missing_name { return none }
		w.qualified(file, qualifier, hint.name)
	}
	return if found is Definition { found } else { none }
}

pub fn (w &World) type_reference(reference TypeReference) ?DefinitionLink {
	index := reference.index
	file := w.scope(index.file) or { return none }
	if voidptr(file.index) != voidptr(index) { return none }
	context := TypeContext.from(index, reference.owner)?
	target := w.type_name(context, reference.spelling)?
	return DefinitionLink{reference.range, target}
}

fn (w &World) type_name(context &TypeContext, spelling string) ?DefinitionTarget {
	name := Identifier.unescape(spelling)
	if symbol := context.parameter(name) {
		return w.definition(symbol)
	}
	if hir.is_builtin_type(name) || name.starts_with('$') {
		return none
	}
	hint := TypeHint.named(name)?
	definition := w.resolve_type(*context, hint)?
	if !definition.is_type() {
		return none
	}
	return w.definition(definition.id)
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

pub fn (w &World) declared_type_target(target DefinitionTarget) ?DefinitionTarget {
	symbol := target.symbol
	if symbol.kind == .parameter { return target }
	file := w.scope(symbol.owner.file)?
	item := file.index.item(symbol.owner)?
	if NominalKind.owner(item.kind) != none { return target }
	match item.kind {
		.enum_variant, .sum_variant {
			return w.nominal_target(file.index.id(item.parent))
		}
		.foreign_struct, .foreign_union { return target }
		.function_declaration, .foreign_function { return none }
		.interface_method { return none }
		else {}
	}
	typ := w.value_type(symbol.owner)?
	return w.nominal_target(typ.nominal.owner)
}

fn (w &World) nominal_target(owner ItemId) ?DefinitionTarget {
	file := w.scope(owner.file)?
	symbol := file.index.declaration(owner, 0)?
	return file.index.definition(symbol)
}
