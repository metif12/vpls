module hir

pub enum ValueUse as u8 {
	invalid
	construct
	typed
	call
	application
	specialize
	address
	dereference
	index
	option
	result
	unwrap
	checked_index
}

@[noinit]
pub struct ValueOrigin {
	start int
	end   int
pub:
	reference ReferenceId @[required]
}

pub fn (o ValueOrigin) plain() bool {
	return o.start == o.end
}

@[noinit]
pub struct ValueUses {
	values []ValueUse
	end    int
mut:
	next int
}

pub fn (mut u ValueUses) next() ?ValueUse {
	if u.next == u.end {
		return none
	}
	value := u.values[u.next]
	u.next++
	return value
}

pub fn (b &Body) projections(origin ValueOrigin) ValueUses {
	return ValueUses{b.projections, origin.end, origin.start}
}

fn (mut l BodyLowering) project(origin ValueOrigin,
	use ValueUse) ValueOrigin {
	last := origin.end - 1
	previous := l.projections[last] or { ValueUse.invalid }
	indexed := !origin.plain() && previous in [.index, .application]
	indexed_use := match use {
		.option { ValueUse.invalid }
		.result, .unwrap { ValueUse.checked_index }
		else { use }
	}
	if indexed && indexed_use != use {
		l.projections[last] = indexed_use
		return origin
	}
	start := if origin.plain() { l.projections.len } else { origin.start }
	l.projections << use
	return ValueOrigin{start, l.projections.len, origin.reference}
}
