module parser

import modules.syntax { Kind, Marker }
import modules.lexer

struct ListGrammar {
	end       lexer.Kind = .right_brace
	separator lexer.Kind
	typed     bool
	required  bool
}

struct Sequence {
	marker     Marker @[required]
	checkpoint ?int
	kind       Kind
	scope      Scope
	first      bool = true
	outline    ?&OutlineBody
}

fn (list Sequence) grammar() ListGrammar {
	paren := ListGrammar{ end: .right_paren, separator: .comma }
	bracket := ListGrammar{ end: .right_bracket, separator: .comma }
	types := ListGrammar{ ...paren, typed: true }
	required := ListGrammar{ ...types, required: true }
	generic := ListGrammar{ ...required, end: .right_bracket }
	return match list.kind {
		.receiver, .parenthesized_type { required }
		.generic_type, .generic_parameters { generic }
		.declaration_parameters, .parameter_list { types }
		.call_expression, .attribute_arguments { paren }
		.attribute_list { ListGrammar{ ...bracket, separator: .semicolon } }
		.array_initializer, .array_literal { bracket }
		.construction_body { ListGrammar{ separator: .comma } }
		.global_list { ListGrammar{ end: .right_paren } }
		else { ListGrammar{} }
	}
}

fn (list Sequence) resume(mut state Parser) Dispatch {
	if state.current() == .eof { return list.finish(mut state) }
	kind := list.kind
	separated := kind !in [.block, .root, .comptime_block]
	cursor := list.checkpoint
	if cursor != none && (separated || state.cursor == cursor) {
		return list.separate(mut state, cursor)
	}
	section := kind == .member_list && list.scope.owner != .enum_declaration
	if section && state.member_section() { return list }
	comptime := kind == .match_body && state.current() == .dollar
	if comptime && state.peek() == .kw_else { state.bump() }
	if list.boundary(mut state) { return list.finish(mut state) }
	if list.skip(mut state) { return list }
	next := Sequence{ ...list, checkpoint: state.cursor, first: false }
	state.pending << next
	return list.item(mut state)
}

fn (list Sequence) parameter(mut state Parser) Dispatch {
	node := Node{state.builder.start(), .parameter}
	current := state.current()
	modifier := match current {
		.kw_mut { true }
		.kw_shared, .kw_atomic { state.peek() == .identifier }
		else { false }
	}
	if modifier { state.bump() }
	identifier := state.current() == .identifier
	declared := list.kind == .declaration_parameters
	if !declared || list.scope.owner == .function_expression {
		mode := if identifier { TypeMode.parameter } else { .normal }
		return state.wrap(node, mode)
	}
	if current == .ellipsis || (identifier && state.peek() == .right_paren) {
		return state.wrap(node, TypeMode.normal)
	}
	name := state.builder.start()
	if state.current() in [.kw_type, .kw_module, .kw_shared] {
		state.bump()
	} else {
		state.expect(.identifier)
	}
	state.builder.complete(name, .parameter_name)
	for state.take(.comma) {
		next := state.builder.start()
		state.expect(.identifier)
		state.builder.complete(next, .parameter_name)
	}
	return state.wrap(node, TypeMode.normal)
}

fn (list Sequence) boundary(mut state Parser) bool {
	current := state.current()
	kind := list.kind
	if kind == .root { return false }
	if current == .right_brace { return true }
	if kind == .comptime_block {
		if current == .kw_else { return true }
		return list.scope.site == .block && state.block_boundary()
	}
	if kind == .member_list {
		return state.member_boundary(list.scope.owner)
	}
	if kind in [.attribute_list, .attribute_arguments] {
		return state.attribute_boundary(kind)
	}
	match kind {
		.block { return state.block_boundary() }
		.global_list { return state.global_boundary() }
		.sql_body { return state.declaration_start() }
		else {}
	}
	fields := kind in [.call_expression, .construction_body]
	if fields && state.named_argument() { return false }
	typed := list.grammar().typed
	branches := kind in [.match_body, .select_body]
	call := kind == .call_expression
	after_argument := call && list.checkpoint != none
	named := call || kind == .declaration_parameters
	parameter := named && current in [.kw_type, .kw_module]
	return match current {
		.right_paren, .right_bracket { true }
		.interpolation_end, .string_end { true }
		.kw_else { !branches }
		.kw_or { !typed && !branches }
		.semicolon { typed || call }
		.colon { typed || (after_argument && !state.line_break) }
		.range { call }
		.left_brace { typed }
		else { !parameter && state.declaration_start() }
	}
}

fn (list Sequence) finish(mut state Parser) Dispatch {
	kind := list.kind
	if kind == .root { return state.advance() }
	if body := list.outline {
		clean := body.issues == state.diagnostics.len
		closed := state.current() == .right_brace
		if closed && clean { state.builder.elide(body.mark) }
	}
	grammar := list.grammar()
	if list.first && grammar.required { state.missing(.expected_type, .eof) }
	attribute := kind == .attribute_list && list.checkpoint == none
	if attribute && state.current() == .right_bracket {
		state.expect(.identifier)
	}
	state.expect(grammar.end)
	if kind in [.array_initializer, .array_literal] {
		return state.array_suffix(Node{list.marker, list.kind})
	}
	return state.complete(list.marker, kind)
}

fn (list Sequence) separate(mut state Parser, cursor int) Dispatch {
	kind := list.kind
	if list.boundary(mut state) {
		if kind != .member_list { return list.finish(mut state) }
		return Sequence{ ...list, checkpoint: none }
	}
	separator := list.separator(mut state)
	if kind == .receiver { state.report(.unexpected_token, .right_paren) }
	if separator != .eof { state.expect(separator) }
	array := kind in [.array_initializer, .array_literal]
	next_kind := if array { Kind.array_literal } else { kind }
	state.progress(cursor)
	next := Sequence{ ...list, kind: next_kind, checkpoint: none }
	return next.resume(mut state)
}

fn (list Sequence) separator(mut state Parser) lexer.Kind {
	kind := list.kind
	current := state.current()
	if kind == .construction_body && current in [.comma, .semicolon] {
		return current
	}
	if kind == .construction_body && state.named_argument() { return .eof }
	if !state.line_break { return list.grammar().separator }
	if kind == .construction_body { return .eof }
	if kind == .call_expression {
		if current == .colon || state.named_argument() { return .eof }
	}
	array := kind in [.array_initializer, .array_literal]
	if array && current != .comma { return .eof }
	return list.grammar().separator
}

fn (list Sequence) skip(mut state Parser) bool {
	kind := list.kind
	blocks := kind in [.block, .global_list, .sql_body]
	branches := kind in [.match_body, .select_body]
	if (blocks || branches) && state.take(.semicolon) { return true }
	current := state.current()
	invalid := match kind {
		.global_list { !current.is_word() && current != .attribute_start }
		.match_body, .select_body { current in [.comma, .colon, .range] }
		else { false }
	}
	if !invalid { return false }
	expected := if kind == .global_list { lexer.Kind.identifier } else { .eof }
	marker := state.builder.start()
	state.report(.unexpected_token, expected)
	state.bump()
	state.builder.complete(marker, .error)
	return true
}

fn (list Sequence) item(mut state Parser) Dispatch {
	return match list.kind {
		.root { state.file_item() }
		.block { state.statement() }
		.comptime_block { Invocation[Scope]{list.scope, Parser.scoped_item} }
		.member_list { state.member_item(list.scope) }
		.match_body { state.match_branch(list.scope) }
		.select_body { state.select_branch() }
		.global_list { state.global_binding() }
		.sql_body { state.sql_statement() }
		.call_expression { state.argument() }
		.array_initializer, .array_literal { state.array_item() }
		.construction_body { state.construct_item(list.scope.owner) }
		.attribute_list { state.attribute_item(.attribute) }
		.attribute_arguments { state.attribute_item(.attribute_argument) }
		.generic_parameters { state.generic_parameter() }
		.declaration_parameters { list.parameter(mut state) }
		.parameter_list, .receiver { list.parameter(mut state) }
		else { TypeMode.normal.resume(mut state) }
	}
}

struct ListStart {
	kind    Kind = .block
	scope   Scope
	opening lexer.Kind = .left_brace
}

fn (list ListStart) resume(mut state Parser) Dispatch {
	marker := state.builder.start()
	kind := list.kind
	if !state.expect(list.opening) { return state.complete(marker, kind) }
	return Sequence{ marker: marker, kind: kind, scope: list.scope }
}

const statement_block = ListStart{}
const generics = ListStart{.generic_parameters, Scope{}, .left_bracket}

struct Series {
	marker   Marker @[required]
	kind     Kind
	rules    ExprRules
	iterator bool
}

fn (series Series) resume(mut state Parser) Dispatch {
	state.pending << SeriesTail(series)
	match series.kind {
		.implements_clause, .sum_type { return TypeMode.normal }
		.named_variants { return state.sum_variant() }
		.match_patterns { return state.match_pattern() }
		.guard_bindings { return state.guard_operand() }
		.lock_clause { return head_expr }
		.sql_clause { return state.sql_assignment() }
		else {}
	}
	state.take(.kw_mut)
	binding := series.iterator && state.current().is_binding_name()
	if binding && state.peek() == .kw_in {
		return state.complete(state.open(), .name)
	}
	return Expression{ rules: series.rules }.resume(mut state)
}

type SeriesTail = Series

fn (tail SeriesTail) resume(mut state Parser) Dispatch {
	series := Series(tail)
	kind := series.kind
	line := match kind {
		.match_patterns, .guard_bindings { true }
		.expression_list { series.rules.has(.line_sensitive) }
		else { false }
	}
	sum := kind in [.sum_type, .named_variants]
	separator := if sum { lexer.Kind.pipe } else { .comma }
	if state.current() == separator && !(line && state.line_break) {
		state.bump()
		return series
	}
	return state.complete(series.marker, series.kind)
}
