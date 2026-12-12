module parser

import modules.syntax { Kind, Marker }
import modules.lexer

struct Sequence {
	marker     Marker @[required]
	checkpoint ?int
	kind       Kind
	scope      Scope
	first      bool = true
	outline    ?&OutlineBody
}

fn (list &Sequence) grammar() ListGrammar {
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
	if state.current() == .eof {
		return state.sequence_end(list)
	}
	kind := list.kind
	separated := kind !in [.block, .root, .comptime_block]
	cursor := list.checkpoint
	if cursor != none && (separated || state.cursor == cursor) {
		return state.sequence_next(list, cursor)
	}
	section := kind == .member_list && list.scope.owner != .enum_declaration
	if section && state.member_section() {
		return list
	}
	comptime := kind == .match_body && state.current() == .dollar
	if comptime && state.peek() == .kw_else { state.bump() }
	if state.sequence_boundary(list) {
		return state.sequence_end(list)
	}
	if state.sequence_skip(kind) {
		return list
	}
	next := Sequence{ ...list, checkpoint: state.cursor, first: false }
	state.pending << next
	return state.sequence_item(list)
}

fn (list &Sequence) operand(mut state Parser) Dispatch {
	declared := list.kind == .declaration_parameters
	if declared && list.scope.owner != .function_expression {
		return state.parameter_declaration()
	}
	return match list.kind {
		.call_expression { state.argument() }
		.array_initializer, .array_literal { state.array_item() }
		.construction_body { state.construct_item(list.scope.owner) }
		.attribute_list, .attribute_arguments {
			args := list.kind == .attribute_arguments
			state.attribute_item(args)
		}
		.generic_parameters { state.generic_parameter() }
		.parameter_list, .declaration_parameters, .receiver {
			state.type_parameter()
		}
		else { TypeMode.normal.resume(mut state) }
	}
}

struct ListGrammar {
	end       lexer.Kind = .right_brace
	separator lexer.Kind
	typed     bool
	required  bool
}

struct ListStart {
	kind    Kind = .block
	scope   Scope
	opening lexer.Kind = .left_brace
}

const statement_block = ListStart{}
const generics = ListStart{.generic_parameters, Scope{}, .left_bracket}

fn (list ListStart) resume(mut state Parser) Dispatch {
	marker := state.builder.start()
	kind := list.kind
	if !state.expect(list.opening) { return state.complete(marker, kind) }
	return Sequence{ marker: marker, kind: kind, scope: list.scope }
}

fn (mut p Parser) sequence_boundary(list &Sequence) bool {
	current := p.current()
	kind := list.kind
	match kind {
		.root { return false }
		.block { return p.block_boundary() }
		.comptime_block {
			block := list.scope.site == .block && p.block_boundary()
			return block || current in [.right_brace, .kw_else]
		}
		.global_list { return p.global_boundary() }
		.sql_body {
			return current == .right_brace || p.declaration_start()
		}
		.member_list {
			closing := current == .right_brace || p.outer_attributes()
			return closing || p.member_boundary(list.scope.owner)
		}
		.attribute_list, .attribute_arguments {
			return p.attribute_boundary(kind == .attribute_arguments)
		}
		else {}
	}
	fields := kind in [.call_expression, .construction_body]
	if fields && p.named_argument() { return false }
	typed := list.grammar().typed
	branches := kind in [.match_body, .select_body]
	call := kind == .call_expression
	after_argument := call && list.checkpoint != none
	named := call || kind == .declaration_parameters
	parameter := named && current in [.kw_type, .kw_module]
	return match current {
		.right_brace, .right_paren, .right_bracket { true }
		.interpolation_end, .string_end { true }
		.kw_else { !branches }
		.kw_or { !typed && !branches }
		.semicolon { typed || call }
		.colon { typed || (after_argument && !p.line_break) }
		.range { call }
		.left_brace { typed }
		else { !parameter && p.declaration_start() }
	}
}

fn (mut p Parser) sequence_end(list &Sequence) Dispatch {
	kind := list.kind
	if kind == .root { return p.advance() }
	if body := list.outline {
		clean := body.issues == p.diagnostics.len
		closed := p.current() == .right_brace
		if closed && clean { p.builder.elide(body.mark) }
	}
	grammar := list.grammar()
	if list.first && grammar.required { p.missing(.expected_type, .eof) }
	attribute := kind == .attribute_list && list.checkpoint == none
	if attribute && p.current() == .right_bracket { p.expect(.identifier) }
	p.expect(grammar.end)
	if kind in [.array_initializer, .array_literal] {
		return p.array_suffix(Node{list.marker, list.kind})
	}
	return p.complete(list.marker, kind)
}

fn (mut p Parser) sequence_next(list &Sequence, cursor int) Dispatch {
	kind := list.kind
	if p.sequence_boundary(list) {
		if kind != .member_list { return p.sequence_end(list) }
		next := Sequence{ ...list, checkpoint: none }
		return next.resume(mut p)
	}
	separator := p.sequence_separator(list)
	if kind == .receiver { p.report(.unexpected_token, .right_paren) }
	if separator != .eof { p.expect(separator) }
	array := kind in [.array_initializer, .array_literal]
	next_kind := if array { Kind.array_literal } else { kind }
	p.progress(cursor)
	next := Sequence{ ...list, kind: next_kind, checkpoint: none }
	return next.resume(mut p)
}

fn (mut p Parser) sequence_separator(list &Sequence) lexer.Kind {
	kind := list.kind
	current := p.current()
	if kind == .construction_body && current in [.comma, .semicolon] {
		return current
	}
	optional := match kind {
		.call_expression {
			p.line_break && (current == .colon || p.named_argument())
		}
		.array_initializer, .array_literal { current != .comma && p.line_break }
		.construction_body { p.line_break || p.named_argument() }
		else { false }
	}
	return if optional { .eof } else { list.grammar().separator }
}

fn (mut p Parser) sequence_skip(kind syntax.Kind) bool {
	separated := match kind {
		.block, .global_list, .sql_body { true }
		.match_body, .select_body { true }
		else { false }
	}
	if separated && p.take(.semicolon) {
		return true
	}
	current := p.current()
	invalid := match kind {
		.global_list { !current.is_word() && current != .attribute_start }
		.match_body, .select_body { current in [.comma, .colon, .range] }
		else { false }
	}
	if !invalid { return false }
	expected := if kind == .global_list { lexer.Kind.identifier } else { .eof }
	marker := p.builder.start()
	p.report(.unexpected_token, expected)
	p.bump()
	p.builder.complete(marker, .error)
	return true
}

fn (mut p Parser) sequence_item(list &Sequence) Dispatch {
	return match list.kind {
		.root { p.file_item() }
		.block { p.statement() }
		.comptime_block { Invocation[Scope]{list.scope, Parser.scoped_item} }
		.member_list { p.member_item(list.scope) }
		.match_body { p.match_branch(list.scope) }
		.select_body { p.select_branch() }
		.global_list { p.global_binding() }
		.sql_body { p.sql_statement() }
		else { list.operand(mut p) }
	}
}

fn (mut p Parser) named_argument() bool {
	word := p.current().is_word()
	return word && p.peek() == .colon
}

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

fn (mut p Parser) values(expr Expression) Series {
	return Series{
		marker: p.builder.start()
		kind:   .expression_list
		rules:  expr.rules
	}
}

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
