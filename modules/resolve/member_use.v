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
	field_value
	field_call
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
		.method_value, .method_call { u }
		else { none }
	}
}

struct MemberPriority {
	primary   MemberUse
	secondary MemberUse
}

fn (u MemberUse) promotion() MemberPriority {
	return match u {
		.instance_value { MemberPriority{.field_value, .method_value} }
		.instance_call { MemberPriority{.method_call, .field_call} }
		else { MemberPriority{u, u} }
	}
}

fn (u MemberUse) rank(kind DeclarationKind) MemberRank {
	primary, secondary := match u {
		.instance_value { kind == .field, kind == .method }
		.instance_call { kind == .method, kind == .field }
		.type_value { kind == .enum_member, kind == .function }
		.type_call { kind == .function, kind == .enum_member }
		.field, .layout, .field_value { kind == .field, false }
		.method_call { kind == .method, false }
		.field_call { false, kind == .field }
		.method_value { false, kind == .method }
	}
	return match true {
		primary { .primary }
		secondary { .secondary }
		else { .absent }
	}
}
