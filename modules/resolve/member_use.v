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
}

fn (r ReceiverKind) member_use(kind ReferenceKind) ?MemberUse {
	if r == .instance {
		return match kind {
			.value { MemberUse.instance_value }
			.callee { MemberUse.instance_call }
			else { none }
		}
	}
	if r != .type_name {
		return none
	}
	return match kind {
		.value { MemberUse.type_value }
		.callee { MemberUse.type_call }
		.field { MemberUse.field }
		.layout_field { MemberUse.layout }
		else { none }
	}
}

enum MemberRank as u8 {
	absent
	primary
	secondary
}

struct MemberPriority {
	primary   MemberUse
	secondary MemberUse
}

fn (u MemberUse) rank(kind DeclarationKind) MemberRank {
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
