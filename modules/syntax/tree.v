module syntax

import modules.lexer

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
	sum_type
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
	lifetime_type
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
	interface_method
	struct_type
	union_type
	declaration_name
	generic_parameters
	type_constraint
	declaration_parameters
	receiver
	block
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
	named_type
	qualified_type
	generic_type
	reference_type
	option_type
	result_type
	modified_type
	variadic_type
	array_type
	fixed_array_type
	map_type
	channel_type
	thread_type
	parenthesized_type
	function_type
	parameter_list
	parameter
	parameter_name
	typeof_type
	error
	missing
}

struct Entry {
	kind  Kind
	token lexer.Kind
mut:
	width int
	next  int
}

@[heap; noinit]
pub struct Tree {
	primary Segment
	tail    []Segment
pub:
	source string
}

pub fn (a Tree) == (b Tree) bool {
	if a.source != b.source || a.len() != b.len() { return false }
	for index in 0 .. a.len() {
		if a.entry(index) != b.entry(index) { return false }
	}
	return true
}

pub fn (t &Tree) walk() Walk {
	return Walk{
		tree: t
		end:  t.len()
		deep: true
	}
}

pub fn (t &Tree) root() Element {
	entry := t.entry(0)
	return Element{
		tree:  t
		limit: entry.next
		kind:  .root
		end:   entry.width
	}
}

@[noinit]
pub struct Element {
	index int
	limit int
pub:
	tree  &Tree
	kind  Kind
	token lexer.Kind
	start int
	end   int
}

pub fn (e Element) text() string {
	return e.tree.source[e.start..e.end]
}

pub fn (e Element) write_to[T](mut output T) {
	for offset in e.start .. e.end {
		output.write_u8(e.tree.source[offset])
	}
}

pub fn (e Element) matches(text string) bool {
	mut matched := e.end - e.start == text.len
	mut offset := 0
	for matched && offset < text.len {
		actual := e.tree.source[e.start + offset]
		matched = actual == text[offset]
		offset++
	}
	return matched
}

pub fn (e Element) same_syntax(other Element) bool {
	count := e.limit - e.index
	if count != other.limit - other.index { return false }
	width := e.end - e.start
	if width != other.end - other.start { return false }
	for offset in 0 .. count {
		left := e.tree.entry(e.index + offset)
		right := other.tree.entry(other.index + offset)
		if left != right { return false }
	}
	for offset in 0 .. width {
		left := e.tree.source[e.start + offset]
		right := other.tree.source[other.start + offset]
		if left != right { return false }
	}
	return true
}

pub fn (e Element) children() Walk {
	return Walk{
		tree:   e.tree
		end:    e.limit
		index:  e.index + 1
		offset: e.start
	}
}

pub fn (e Element) trivia() Walk {
	children := e.children()
	mut index, mut offset := children.end, e.end
	for index > children.index {
		entry := e.tree.entry(index - 1)
		if entry.kind != .token || !entry.token.is_trivia() {
			break
		}
		index--
		offset -= entry.width
	}
	return Walk{ ...children, index: index, offset: offset }
}

pub fn (e Element) walk() Walk {
	return Walk{
		tree:   e.tree
		end:    e.limit
		deep:   true
		index:  e.index
		offset: e.start
	}
}

pub fn (e Element) lookup(kind Kind) ?Element {
	mut children := e.children()
	return children.seek(kind)
}

pub fn (e Element) prefix(kind Kind) Walk {
	children := e.children()
	mut search := children
	boundary := search.seek(kind) or { return children }
	return Walk{ ...children, end: boundary.index }
}

@[noinit]
pub struct Walk {
	tree &Tree
	end  int
	deep bool
mut:
	index  int
	offset int
}

pub fn Walk.empty(tree &Tree) Walk {
	return Walk{ tree: tree }
}

pub fn Walk.single(node Element) Walk {
	return Walk{
		tree:   node.tree
		end:    node.limit
		index:  node.index
		offset: node.start
	}
}

pub fn (mut w Walk) seek(kind Kind) ?Element {
	mut node := w.next()?
	for node.kind != kind {
		node = w.next()?
	}
	return node
}

pub fn (mut w Walk) node() ?Element {
	mut node := w.next()?
	for node.kind == .token {
		node = w.next()?
	}
	return node
}

pub fn (mut w Walk) token() ?Element {
	mut token := w.seek(.token)?
	for token.token.is_trivia() {
		token = w.seek(.token)?
	}
	return token
}

pub fn (mut w Walk) next() ?Element {
	if w.index >= w.end {
		return none
	}
	entry := w.tree.entry(w.index)
	element := Element{
		tree:  w.tree
		index: w.index
		limit: w.index + entry.next
		kind:  entry.kind
		token: entry.token
		start: w.offset
		end:   w.offset + entry.width
	}
	if !w.deep {
		w.index += entry.next
		w.offset = element.end
		return element
	}
	w.index++
	if element.kind == .token {
		w.offset = element.end
	}
	return element
}
