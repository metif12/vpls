module hir

import math.bits { ones_count_64 }
import modules.lexer { Identifier }

@[noinit]
pub struct ReferenceId {
pub:
	index int @[required]
}

pub fn (a ReferenceId) < (b ReferenceId) bool {
	return a.index < b.index
}

enum OperandKind as u8 {
	none
	reference
	stored
}

@[params]
pub struct ReferenceUse {
	slot   int
	source OperandKind
pub:
	kind ReferenceKind
mut:
	needed bool
}

@[noinit]
pub struct Reference {
	ReferenceUse
pub:
	name  string
	scope ScopeId
}

pub fn (r Reference) identifier() string {
	return Identifier.unescape(r.name)
}

pub fn (r Reference) unqualified() bool {
	if r.source != .none { return false }
	return r.kind !in [.implicit_member, .pattern, .field, .computed]
}

pub fn (r ReferenceUse) operand(body &Body) ?TypeSource {
	return match r.source {
		.none { none }
		.reference { TypeSource(ValueOrigin{ root: ReferenceId{r.slot} }) }
		.stored { body.operands[r.slot] }
	}
}

pub fn (r Reference) qualifier(body &Body) ?ReferenceId {
	if r.source != .reference { return none }
	if r.kind.enum_shorthand() { return none }
	if r.kind in [.field, .layout_field] { return none }
	id := ReferenceId{r.slot}
	return if body.reference(id).unqualified() { id } else { none }
}

pub enum ReferenceKind as u8 {
	value
	discarded
	computed
	write
	callee
	type_name
	signature_type
	capture
	field
	layout_field
	implicit_member
	pattern
}

pub fn (kind ReferenceKind) enum_shorthand() bool {
	return kind in [.implicit_member, .pattern]
}

pub fn (r Reference) occurrence(body &Body) OccurrenceKind {
	if r.kind == .write { return .modification }
	if r.kind != .callee { return .reference }
	function := body.scopes.environment(r.scope).function
	return if function == 0 { OccurrenceKind.call } else { .reference }
}

const input_word_bits = 64

struct InputWord {
	first int
mut:
	bits u64
}

@[noinit]
pub struct BodyInputs {
	words []InputWord
pub:
	len int
}

fn BodyInputs.from(refs []Reference) BodyInputs {
	mut words := []InputWord{}
	mut count := 0
	for i, ref in refs {
		if !ref.needed { continue }
		word := i / input_word_bits
		for words.len <= word { words << InputWord{ first: count } }
		words[word].bits |= u64(1) << (i % input_word_bits)
		count++
	}
	return BodyInputs{words, count}
}

pub fn (b BodyInputs) slot(id ReferenceId) ?int {
	if id.index < 0 { return none }
	word := b.words[id.index / input_word_bits] or { return none }
	bit := u64(1) << (id.index % input_word_bits)
	if word.bits & bit == 0 { return none }
	return word.first + ones_count_64(word.bits & (bit - 1))
}
