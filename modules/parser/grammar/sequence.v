module parser

import modules.syntax { Kind, Marker }
import modules.lexer

struct Sequence {
	marker     Marker @[required]
	checkpoint int = -1
	kind       Kind
	scope      Scope
	first      bool = true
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

fn (list Sequence) resume(mut p Parser) Dispatch {
	if p.current() == .eof {
		return p.sequence_end(list)
	}
	if list.checkpoint >= 0 {
		return p.sequence_next(list)
	}
	kind := list.kind
	section := kind == .member_list && list.scope.owner != .enum_declaration
	if section && p.member_section() {
		return list
	}
	comptime := kind == .match_body && p.current() == .dollar
	if comptime && p.peek() == .kw_else { p.bump() }
	if p.sequence_boundary(list) {
		return p.sequence_end(list)
	}
	if p.sequence_skip(kind) {
		return list
	}
	next := Sequence{ ...list, checkpoint: p.cursor, first: false }
	p.pending << next
	return p.sequence_item(list)
}

fn (list &Sequence) operand(mut p Parser) Dispatch {
	declared := list.kind == .declaration_parameters
	if declared && list.scope.owner != .function_expression {
		return p.parameter_declaration()
	}
	return match list.kind {
		.call_expression { p.argument() }
		.array_initializer, .array_literal { p.array_item() }
		.construction_body { p.construct_item(list.scope.owner) }
		.attribute_list, .attribute_arguments {
			args := list.kind == .attribute_arguments
			p.attribute_item(args)
		}
		.generic_parameters { p.generic_parameter() }
		.parameter_list, .declaration_parameters, .receiver {
			p.type_parameter()
		}
		else { TypeMode.normal.resume(mut p) }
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

fn (list ListStart) resume(mut p Parser) Dispatch {
	marker := p.builder.start()
	if !p.expect(list.opening) { return p.complete(marker, list.kind) }
	return Sequence{ marker: marker, kind: list.kind, scope: list.scope }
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
	named := call || kind == .declaration_parameters
	parameter := named && current in [.kw_type, .kw_module]
	return match current {
		.right_brace, .right_paren, .right_bracket { true }
		.interpolation_end, .string_end { true }
		.kw_else { !branches }
		.kw_or { !typed && !branches }
		.semicolon { typed || call }
		.colon { typed || (call && list.checkpoint >= 0 && !p.line_break) }
		.range { call }
		.left_brace { typed }
		else { !parameter && p.declaration_start() }
	}
}

fn (mut p Parser) sequence_end(list &Sequence) Dispatch {
	kind := list.kind
	if kind == .root { return p.advance() }
	grammar := list.grammar()
	if list.first && grammar.required { p.missing(.expected_type, .eof) }
	attribute := kind == .attribute_list && list.checkpoint < 0
	if attribute && p.current() == .right_bracket { p.expect(.identifier) }
	p.expect(grammar.end)
	if kind in [.array_initializer, .array_literal] {
		return p.array_suffix(Node{list.marker, list.kind})
	}
	return p.complete(list.marker, kind)
}

fn (mut p Parser) sequence_next(list &Sequence) Dispatch {
	kind := list.kind
	if p.sequence_boundary(list) {
		if kind != .member_list { return p.sequence_end(list) }
		next := Sequence{ ...list, checkpoint: -1 }
		return next.resume(mut p)
	}
	separator := p.sequence_separator(list)
	if kind == .receiver { p.report(.unexpected_token, .right_paren) }
	if separator != .eof { p.expect(separator) }
	array := kind in [.array_initializer, .array_literal]
	next_kind := if array { Kind.array_literal } else { kind }
	p.progress(list.checkpoint)
	next := Sequence{ ...list, kind: next_kind, checkpoint: -1 }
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
		.block { Entry{Parser.statement} }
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

fn (series Series) resume(mut p Parser) Dispatch {
	p.pending << SeriesTail(series)
	match series.kind {
		.implements_clause, .sum_type { return TypeMode.normal }
		.named_variants { return p.sum_variant() }
		.match_patterns { return p.match_pattern() }
		.guard_bindings { return p.guard_operand() }
		.lock_clause { return head_expr }
		.sql_clause { return p.sql_assignment() }
		else {}
	}
	p.take(.kw_mut)
	if series.iterator && p.current().is_binding_name() {
		if p.peek() == .kw_in { return p.complete(p.open(), .name) }
	}
	return Expression{ rules: series.rules }.resume(mut p)
}

fn (mut p Parser) values(expr Expression) Series {
	return Series{
		marker: p.builder.start()
		kind:   .expression_list
		rules:  expr.rules
	}
}

fn (tail SeriesTail) resume(mut p Parser) Dispatch {
	series := Series(tail)
	kind := series.kind
	line := match kind {
		.match_patterns, .guard_bindings { true }
		.expression_list { series.rules.has(.line_sensitive) }
		else { false }
	}
	sum := kind in [.sum_type, .named_variants]
	separator := if sum { lexer.Kind.pipe } else { .comma }
	if p.current() == separator && !(line && p.line_break) {
		p.bump()
		return series
	}
	return p.complete(series.marker, series.kind)
}
