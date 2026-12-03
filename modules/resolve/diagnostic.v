module resolve

import modules.hir { Body, Span, TypeCheck, TypeClass }

pub struct TypeMismatch {
	Span
pub:
	expected string
	actual   string
}

pub fn (issue TypeMismatch) message() string {
	return 'expected `${issue.expected}`, got `${issue.actual}`'
}

pub fn (mut labels TypeLabels) check(body &Body, checks []TypeCheck,
	mut issues []TypeMismatch) ! {
	if checks.len == 0 { return }
	mut binder := BodyBinder.new(labels.world, body, labels.index)
	binder.inputs_before(body.references.len)!
	for check in checks {
		expected := binder.expected_type(check.expected) or { continue }
		actual := binder.instance(check.actual) or { continue }
		if !labels.world.incompatible(expected, actual) { continue }
		want := labels.format(expected) or { continue }
		got := labels.format(actual) or { continue }
		issues << TypeMismatch{ Span: check.range, expected: want, actual: got }
	}
}

fn (typ ValueType) value_class() TypeClass {
	if typ.shape.head() != .nominal { return .opaque }
	head := typ.head
	if head is Nominal && head.kind == .aggregate { return .aggregate }
	if head !is string { return .opaque }
	kind := TypeClass.builtin(head) or { return .opaque }
	return if kind == .character { TypeClass.integer } else { kind }
}

fn (w &World) incompatible(expected ValueType, actual ValueType) bool {
	mut want := w.representation(expected) or { return false }
	mut got := w.representation(actual) or { return false }
	for {
		layer := want.shape.head()
		other := got.shape.head()
		if layer == .fallible && got.nominal() != none { return false }
		use := match layer {
			.optional, .fallible { hir.ValueUse.unwrap }
			.array { hir.ValueUse.index }
			else { break }
		}
		if use == .index && other != layer { break }
		want = want.project(use) or { return false }
		if other == layer { got = got.project(use) or { return false } }
	}
	left, right := want.value_class(), got.value_class()
	if left == .floating && right == .integer { return false }
	if want.shape.head() == .array { return right !in [.opaque, .aggregate] }
	if got.shape.head() == .array { return left !in [.opaque, .aggregate] }
	if left == .opaque || right == .opaque { return false }
	if left != right { return true }
	if left != .aggregate || want.head == got.head { return false }
	base := want.nominal() or { return false }
	return !w.embeds(got, base)
}
