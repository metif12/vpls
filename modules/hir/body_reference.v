module hir

import math.bits { ones_count_64 }
import modules.lexer { Identifier }

@[noinit]
pub struct ReferenceId {
pub:
	index int @[required]
}

pub fn (a ReferenceId) < (other ReferenceId) bool {
	return a.index < other.index
}

enum OperandKind as u8 {
	none
	reference
	path
	stored
}

pub struct Refinement {
pub:
	call  ?ReferenceId
	value ?ValueOrigin
}

pub struct ReferenceUse {
	slot   int
	source OperandKind
pub:
	kind ReferenceKind
}

struct Spelling {
pub:
	name string
}

type InternedName = &Spelling

type NamePool = map[string]InternedName

const unnamed = &Spelling{}

fn (mut names NamePool) intern(word string) InternedName {
	if known := names[word] { return known }
	spelling := &Spelling{word.clone()}
	names[word] = spelling
	return spelling
}

@[noinit]
pub struct Reference {
	ReferenceUse
	InternedName = unnamed
pub:
	scope      ScopeId
	refinement ?&Refinement
}

pub fn (a Reference) == (other Reference) bool {
	if a.ReferenceUse != other.ReferenceUse { return false }
	if a.scope != other.scope { return false }
	return a.name == other.name && a.refinement == other.refinement
}

pub fn (r Reference) identifier() string {
	return Identifier.unescape(r.name)
}

pub fn (r Reference) unqualified() bool {
	if r.source != .none { return false }
	return r.kind !in [.implicit_member, .pattern, .field, .computed]
}

pub fn (r ReferenceUse) operand(body &Body) ?ExpectedType {
	return match r.source {
		.none { none }
		.reference, .path {
			origin := ValueOrigin{ root: ReferenceId{r.slot} }
			ExpectedType{ source: origin }
		}
		.stored { body.operands[r.slot] }
	}
}

pub fn (r Reference) qualifier(body &Body) ?ReferenceId {
	if r.source != .path { return none }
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
	function := body.scopes[r.scope.index].function
	return if function == 0 { OccurrenceKind.call } else { .reference }
}

const input_word_bits = 64

struct InputWord {
	first int
	bits  u64
}

type InputSet = []u64

fn (id ReferenceId) bit() u64 {
	return u64(1) << (id.index % input_word_bits)
}

fn (mut s InputSet) include(root ValueRoot) {
	if root !is ReferenceId { return }
	index := root.index / input_word_bits
	for s.len <= index { s << u64(0) }
	s[index] |= root.bit()
}

@[noinit]
pub struct BodyInputs {
	words []InputWord
pub:
	len int
}

fn (mut s InputSet) resolve(body &BodyDetails) BodyInputs {
	for i := body.actuals.entries.len - 1; i >= 0; i-- {
		entry := body.actuals.entries[i]
		id := entry.id
		word := s[id.index / input_word_bits] or { continue }
		if word & id.bit() == 0 { continue }
		args := entry.value.range
		for slot in args.start .. args.end {
			arg := body.evidence[slot]
			if arg is ValueOrigin { s.include(arg.root) }
		}
	}
	mut words := []InputWord{cap: s.len}
	mut count := 0
	for bits in s {
		words << InputWord{count, bits}
		count += ones_count_64(bits)
	}
	return BodyInputs{words, count}
}

pub fn (b BodyInputs) slot(id ReferenceId) ?int {
	if id.index < 0 { return none }
	word := b.words[id.index / input_word_bits] or { return none }
	bit := id.bit()
	if word.bits & bit == 0 { return none }
	return word.first + ones_count_64(word.bits & (bit - 1))
}
