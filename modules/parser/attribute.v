module parser

import modules.lexer
import modules.syntax { Kind }

struct AttributeRule {
	closing   lexer.Kind
	separator lexer.Kind
	item      Kind
}

const attribute_group_rule = AttributeRule{
	closing:   .right_bracket
	separator: .semicolon
	item:      .attribute
}

const attribute_argument_rule = AttributeRule{
	closing:   .right_paren
	separator: .comma
	item:      .attribute_argument
}

fn (mut p Parser) attribute_sequence(task Task) {
	if task.context == .line && p.line_break {
		return
	}
	for task.context == .nested && p.current() == .semicolon {
		p.bump()
	}
	if p.current() != .attribute_start {
		return
	}
	p.tasks << task
	p.attribute_group(.attribute_list)
}

fn (mut p Parser) attribute_group(kind Kind) {
	marker := p.start()
	p.bump()
	items := Task{ step: .attribute_items, marker: marker, kind: kind }
	p.tasks << items
}

fn (mut p Parser) attribute_list(task Task) {
	rule := match task.kind {
		.attribute_arguments { attribute_argument_rule }
		else { attribute_group_rule }
	}
	if p.attribute_list_end(task, rule) {
		return
	}
	next := match task.step {
		.attribute_separator { Step.attribute_items }
		else { Step.attribute_separator }
	}
	p.tasks << Task{ ...task, step: next }
	match task.step {
		.attribute_separator { p.expect(rule.separator) }
		else { p.attribute_item(rule.item) }
	}
}

fn (mut p Parser) attribute_list_end(task Task, rule AttributeRule) bool {
	current := p.current()
	args := rule.item == .attribute_argument
	keyword := !args && current.is_keyword()
	named := keyword && p.peek() in [
		.colon,
		.semicolon,
		.right_bracket,
		.left_paren,
	]
	if named {
		return false
	}
	ended := match current {
		.eof { true }
		.right_bracket, .right_paren { true }
		.left_brace, .right_brace { true }
		.string_end, .interpolation_end { true }
		.semicolon, .colon, .range { args }
		.kw_else, .kw_or { args }
		else { p.declaration_start() }
	}
	if !ended {
		return false
	}
	empty := current == rule.closing && task.step == .attribute_items
	if empty && !args {
		p.expect(.identifier)
	}
	p.expect(rule.closing)
	p.complete(task.marker, task.kind)
	return true
}

fn (mut p Parser) attribute_item(kind Kind) {
	marker := p.start()
	current := p.current()
	finish := Task{ step: .complete, marker: marker, kind: kind }
	p.tasks << finish
	if kind == .attribute && current == .kw_if {
		condition := p.start()
		p.bump()
		end := Task{
			...finish
			marker: condition
			kind:   .attribute_condition
		}
		p.tasks << end
		p.tasks << Task{ step: .expression }
		return
	}
	identifier := current == .identifier
	named := match kind {
		.attribute_argument { identifier && p.peek() == .colon }
		else { identifier || current.is_keyword() }
	}
	literal := current in [.string_start, .raw_string, .number]
	valid := named || literal || kind == .attribute_argument
	if !valid {
		p.report(.unexpected_token, .identifier)
		p.bump()
		return
	}
	if !named {
		p.tasks << Task{ step: .expression }
		return
	}
	p.bump()
	match p.current() {
		.colon {
			p.bump()
			p.tasks << Task{ step: .expression }
		}
		.left_paren { p.attribute_group(.attribute_arguments) }
		else {}
	}
}
