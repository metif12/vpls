module ast

import modules.syntax { Element, Walk }

pub enum SqlRegionKind as u8 {
	clauses
	host
	table
}

@[noinit]
pub struct SqlRegion {
pub:
	kind SqlRegionKind @[required]
	walk Walk          @[required]
}

pub fn SqlRegion.cast(node Element) ?SqlRegion {
	if node.kind !in [.sql_statement, .sql_clause] {
		return none
	}
	mut children := node.children()
	mut keyword := children.token()?
	if keyword.matches('dynamic') {
		keyword = children.token()?
	}
	if keyword.matches('set') {
		value := children.node()?
		if value.kind == .field_initializer {
			return none
		}
		return SqlRegion{.host, Walk.single(value)}
	}
	kind := match true {
		keyword.matches('select'), keyword.matches('delete') {
			SqlRegionKind.clauses
		}
		keyword.matches('insert'), keyword.matches('upsert'),
		keyword.matches('update'), keyword.matches('create'),
		keyword.matches('drop'), keyword.matches('limit'),
		keyword.matches('offset') {
			SqlRegionKind.host
		}
		keyword.matches('from'), keyword.matches('into'),
		keyword.matches('join'), keyword.matches('left'),
		keyword.matches('right'), keyword.matches('inner'),
		keyword.matches('full'), keyword.matches('cross') {
			SqlRegionKind.table
		}
		else { return none }
	}
	return SqlRegion{kind, children}
}
