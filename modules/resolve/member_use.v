module resolve

import modules.ast { DeclarationKind }
import modules.hir { ReferenceKind }

enum MemberUse as u8 {
	instance_value
	instance_call
	type_value
	type_call
	field
	layout
	method_value
	method_call
}

fn (r ReceiverKind) member_use(kind ReferenceKind) ?MemberUse {
	instance := r == .instance
	type_name := r == .type_name
	return match true {
		instance && kind == .value { MemberUse.instance_value }
		instance && kind == .callee { MemberUse.instance_call }
		type_name && kind == .value { MemberUse.type_value }
		type_name && kind == .callee { MemberUse.type_call }
		type_name && kind == .field { MemberUse.field }
		type_name && kind == .layout_field { MemberUse.layout }
		else { none }
	}
}

enum MemberRank as u8 {
	absent
	secondary
	primary
}

fn (u MemberUse) embedded(parent NominalKind, target NominalKind) ?MemberUse {
	if parent == .interface_type || target != .interface_type {
		return u
	}
	return match u {
		.instance_value { MemberUse.method_value }
		.instance_call { MemberUse.method_call }
		else { none }
	}
}

struct MemberPriority {
	primary   MemberUse
	secondary MemberUse
}

fn (u MemberUse) rank(kind DeclarationKind) MemberRank {
	method_only := u in [.method_value, .method_call]
	if method_only && kind != .method {
		return .absent
	}
	if method_only {
		return if u == .method_call { .primary } else { .secondary }
	}
	if kind == .field && u in [.field, .layout] {
		return .primary
	}
	priority := match kind {
		.field { MemberPriority{.instance_value, .instance_call} }
		.method { MemberPriority{.instance_call, .instance_value} }
		.function { MemberPriority{.type_call, .type_value} }
		.enum_member { MemberPriority{.type_value, .type_call} }
		else { return .absent }
	}
	return match u {
		priority.primary { .primary }
		priority.secondary { .secondary }
		else { .absent }
	}
}
