module ast

import modules.syntax { Element, Kind, Walk }

@[noinit]
pub struct ValueInitializer {
pub:
	syntax Element @[required]
}

pub fn ValueInitializer.cast(node Element) ?ValueInitializer {
	if node.kind !in [
		Kind.const_declaration,
		Kind.global_binding,
		Kind.field_declaration,
	]! {
		return none
	}
	mut values := node.children()
	for {
		token := values.token()?
		if token.token == .assign {
			break
		}
	}
	return ValueInitializer{values.node()?}
}

@[noinit]
pub struct EnumBody {
pub:
	syntax Element @[required]
}

pub fn EnumBody.cast(node Element) ?EnumBody {
	if node.kind != .enum_declaration {
		return none
	}
	return EnumBody{node.lookup(.member_list)?}
}

pub enum ArrayEntryKind as u8 {
	dimension
	element
}

@[noinit]
pub struct ArrayEntry {
pub:
	kind   ArrayEntryKind @[required]
	values Walk           @[required]
}

pub fn ArrayEntry.cast(node Element) ?ArrayEntry {
	if node.kind != .field_initializer {
		return none
	}
	mut values := node.children()
	label := values.token()?
	kind := match true {
		label.matches('len') { ArrayEntryKind.dimension }
		label.matches('cap') { ArrayEntryKind.dimension }
		label.matches('init') { ArrayEntryKind.element }
		else { return none }
	}
	if values.token()?.token != .colon {
		return none
	}
	return ArrayEntry{kind, values}
}
