module syntax

import modules.sequence { partition_point }
import modules.text { Change }

pub enum Kind as u8 {
	token
	root
	directive
	attribute_list
	attribute
	attribute_condition
	attribute_arguments
	attribute_argument
	module_declaration
	import_declaration
	import_spec
	import_alias
	import_symbols
	const_declaration
	global_declaration
	global_list
	global_binding
	type_declaration
	function_declaration
	foreign_function
	function_expression
	launch_expression
	send_expression
	lock_expression
	lock_clause
	select_expression
	select_body
	select_branch
	lambda_expression
	lambda_parameters
	lambda_parameter
	builtin_expression
	type_argument
	type_expression
	array_literal
	fixed_array_literal
	array_initializer
	map_expression
	channel_expression
	struct_expression
	construction_body
	field_initializer
	map_entry
	update_expression
	bracket_application
	lifetime
	comptime_if
	comptime_for
	comptime_expression
	comptime_member
	comptime_block
	query_expression
	sql_expression
	sql_body
	sql_statement
	sql_clause
	sql_binary_expression
	asm_expression
	asm_body
	asm_instruction
	asm_operand
	asm_label
	asm_outputs
	asm_inputs
	asm_clobbers
	asm_labels
	asm_constraint
	argument
	guard_bindings
	guard_binding
	goto_statement
	operator_name
	implements_clause
	closure_bindings
	closure_binding
	struct_declaration
	union_declaration
	foreign_struct
	foreign_union
	enum_declaration
	interface_declaration
	member_list
	member_section
	field_declaration
	embedded_type
	enum_variant
	sum_declaration
	named_variants
	sum_variant
	interface_method
	declaration_name
	generic_parameters
	generic_parameter
	declaration_parameters
	receiver
	block
	unparsed_body
	local_declaration
	assignment_statement
	return_statement
	defer_statement
	defer_mode
	assert_statement
	unsafe_expression
	break_statement
	continue_statement
	labeled_statement
	label_reference
	for_statement
	condition_clause
	iterator_clause
	for_clause
	range_expression
	if_expression
	match_expression
	match_body
	match_branch
	match_patterns
	match_pattern
	guard_expression
	expression_statement
	expression_list
	name
	literal
	prefix_expression
	binary_expression
	postfix_expression
	or_expression
	group_expression
	call_expression
	member_expression
	index_expression
	slice_expression
	string_expression
	interpolation
	format_spec
	type_test_expression
	cast_expression
	parameter_list
	parameter
	parameter_name
	error
	missing
	union_type
	named_type
	qualified_type
	generic_type
	reference_type
	option_type
	result_type
	modified_type
	variadic_type
	lifetime_type
	array_type
	fixed_array_type
	map_type
	channel_type
	thread_type
	parenthesized_type
	function_type
	typeof_type
	struct_type
	sum_type
}

@[heap; noinit]
pub struct Tree {
	base     int
	primary  Segment
	segments []Segment
pub:
	source string
}

pub fn (t &Tree) walk() Walk {
	return t.root().walk()
}

pub fn (t &Tree) root() Element {
	entry := t.entry(0)
	return Element{
		tree:  t
		limit: entry.next
		kind:  .root
		start: t.base
		end:   t.base + entry.width
	}
}

pub fn (t &Tree) in_source(source string, start int) !&Tree {
	width := t.entry(0).width
	if start < 0 || start > source.len || width > source.len - start {
		return error('syntax region outside source')
	}
	original := t.source.substr_unsafe(t.base, t.base + width)
	mapped := source.substr_unsafe(start, start + width)
	if original != mapped {
		return error('syntax region does not match source')
	}
	return &Tree{ ...t, base: start, source: source }
}

pub fn (t &Tree) changed_children(previous &Tree) (Walk, int) {
	children := t.root().children()
	prior := previous.root().children()
	if children.offset != prior.offset { return children, 0 }
	limit := children.index + children.common(prior, .identity)
	mut rest := children
	for child in children {
		if child.limit > limit { break }
		if child.kind != .token { rest.skip_children(child) }
	}
	start, end := children.offset, rest.offset
	shared := t.source.substr_unsafe(start, end)
	prior_text := previous.source.substr_unsafe(start, end)
	if shared != prior_text { return children, 0 }
	return rest, end
}

@[noinit]
pub struct Revision {
pub:
	start  int
	before int
	after  int
	nodes  Walk
	tail   ?Walk
}

pub fn (t &Tree) revision(previous &Tree) Revision {
	nodes, start := t.changed_children(previous)
	past, end := previous.source.len, t.source.len
	whole := Revision{start, past, end, nodes, none}
	if start >= end || start >= past { return whole }
	old_text := previous.source.substr_unsafe(start, past)
	new_text := t.source.substr_unsafe(start, end)
	after := start + Change.between(old_text, new_text).after
	mut tail := nodes
	tail.skip_before(after)
	if tail.offset < after { tail.next() or { return whole } }
	shift := end - past
	boundary := tail.offset - shift
	if boundary < start || tail.offset == end { return whole }
	mut old := previous.root().children()
	old.skip_before(boundary)
	if old.offset != boundary { return whole }
	count := tail.end - tail.index
	if count != old.end - old.index { return whole }
	if tail.common(old, .content) != count { return whole }
	tail.node() or { return whole }
	changed := Walk{ ...nodes, end: tail.index }
	before := tail.offset - shift
	return Revision{start, before, tail.offset, changed, tail}
}

fn Tree.from(block Packed, source string) &Tree {
	segment := Segment{block, 0, block.entries.len, 0}
	return &Tree{0, segment, [], source}
}

fn (t &Tree) len() int {
	return t.entry(0).next
}

pub fn (t &Tree) packed_bytes() uint {
	return uint(t.len()) * sizeof(u64)
}

fn (t &Tree) segment(index int) int {
	return int_max(0, partition_point(t.segments, index,
		fn (part Segment, point int) bool { return part.offset <= point }) - 1)
}

@[inline]
fn (t &Tree) entry(index int) NativeEntry {
	relative := index - t.primary.offset
	length := t.primary.end - t.primary.begin
	if u64(relative) < u64(length) {
		return t.primary.block.at(t.primary.begin + relative)
	}
	segment := &t.segments[t.segment(index)]
	return segment.block.at(segment.begin + index - segment.offset)
}

fn (t &Tree) chunk(index int) Segment {
	mut segment := t.primary
	relative := index - segment.offset
	if u64(relative) >= u64(segment.end - segment.begin) {
		segment = t.segments[t.segment(index)]
	}
	start := segment.begin + index - segment.offset
	return Segment{ ...segment, begin: start }
}

fn (t &Tree) append_range(start int, end int, mut segments []Segment) {
	if t.segments.len == 0 {
		t.primary.slice(start, end, mut segments)
		return
	}
	for part in t.segments[t.segment(start)..] {
		if part.offset >= end { break }
		part.slice(start, end, mut segments)
	}
}

fn Tree.compact(mut segments []Segment, source string) &Tree {
	mut blocks := map[voidptr]bool{}
	mut retained, mut used, mut live, mut primary := 0, 0, 0, 0
	for slot, segment in segments {
		length := segment.end - segment.begin
		live += length
		used += length * int(sizeof(u64))
		largest := segments[primary]
		if length > largest.end - largest.begin {
			primary = slot
		}
		address := segment.block.entries.data
		if address in blocks {
			continue
		}
		blocks[address] = true
		retained += segment.block.entries.cap * int(sizeof(u64))
		retained += segment.block.overflow.cap * int(sizeof(NativeEntry))
	}
	metadata := segments.cap * int(sizeof(Segment))
	if retained <= used * 2 && metadata <= used {
		selected := segments[primary]
		return &Tree{0, selected, segments, source}
	}
	mut block := Packed{ entries: []u64{cap: live} }
	for segment in segments { segment.append_entries(mut block) }
	return Tree.from(block, source)
}
