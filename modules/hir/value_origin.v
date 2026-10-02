module hir

pub enum ValueUse as u8 {
	identity
	instance
	construct
	call
	application
}

@[noinit]
pub struct ValueOrigin {
pub:
	reference ReferenceId @[required]
	use       ValueUse
}
