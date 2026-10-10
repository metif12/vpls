module hir

import modules.lexer { Identifier }
import modules.ast { Function, StaticMethod }
import modules.syntax { Element }

pub enum MethodKind as u8 {
	instance
	static_function
	parameterized
}

@[noinit]
pub struct MethodHint {
pub:
	receiver TypeHint   @[required]
	kind     MethodKind @[required]
}

fn MethodHint.lower(node Element) ?MethodHint {
	if method := StaticMethod.cast(node) {
		name := Identifier.unescape(method.owner.text())
		receiver := TypeHint{ name: name }
		return MethodHint{receiver, .static_function}
	}
	function := Function.cast(node)?
	receiver := function.receiver()?
	typ := ShapedType.lower(receiver.typ()?, .nominal)?
	if typ.shape.dereferenced().head() != .nominal {
		return none
	}
	kind := if typ.head.arguments == none {
		MethodKind.instance
	} else {
		MethodKind.parameterized
	}
	return MethodHint{TypeHint.from(typ)?, kind}
}
