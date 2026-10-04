module hir

import modules.syntax { Element }
import modules.ast { StaticMethod }

fn Modifiers.read(node Element) Modifiers {
	mut flags := Modifiers.zero()
	if StaticMethod.cast(node) != none {
		flags.set(.method)
	}
	mut children := node.children()
	for child in children {
		if child.kind == .token && child.token == .kw_pub {
			flags.set(.exported)
		}
		if child.kind == .receiver {
			flags.set(.method)
		}
		if child.kind == .attribute_list && Modifiers.gated(child) {
			flags.set(.conditional)
		}
	}
	return flags
}

fn Modifiers.gated(attributes Element) bool {
	mut walk := attributes.walk()
	for node in walk {
		if node.kind == .attribute_condition {
			return true
		}
	}
	return false
}
