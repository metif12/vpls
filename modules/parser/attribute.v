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

fn (mut p Parser) attributes(trailing bool, _ Parsed) Parsed {
	if trailing && p.line_break {
		return Parsed{}
	}
	for !trailing && p.current() == .semicolon {
		p.bump()
	}
	if p.current() != .attribute_start {
		return Parsed{}
	}
	return p.call(false, Parser.attribute_group, trailing, Parser.attributes)
}

fn (mut p Parser) attribute_group(args bool, _ Parsed) Parsed {
	marker := p.start()
	p.bump()
	kind := if args { Kind.attribute_arguments } else { Kind.attribute_list }
	return p.tail_call(Node{marker, kind}, Parser.attribute_items)
}

fn (node Node) attribute_rule() AttributeRule {
	return if node.kind == .attribute_arguments {
		attribute_argument_rule
	} else {
		attribute_group_rule
	}
}

fn (mut p Parser) attribute_items(node Node, _ Parsed) Parsed {
	rule := node.attribute_rule()
	if p.attribute_boundary(rule) {
		if p.current() == rule.closing && rule.item == .attribute {
			p.expect(.identifier)
		}
		p.expect(rule.closing)
		return p.complete(node.marker, node.kind)
	}
	sequence := Sequence[Node]{node, p.cursor}
	args := rule.item == .attribute_argument
	return p.call(args, Parser.attribute_item, sequence, Parser.attribute_next)
}

fn (mut p Parser) attribute_next(list Sequence[Node], _ Parsed) Parsed {
	node := list.state
	rule := node.attribute_rule()
	if p.attribute_boundary(rule) {
		p.expect(rule.closing)
		return p.complete(node.marker, node.kind)
	}
	p.expect(rule.separator)
	p.progress(list.cursor)
	return p.tail_call(node, Parser.attribute_items)
}

fn (mut p Parser) attribute_boundary(rule AttributeRule) bool {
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
	return match current {
		.eof { true }
		.right_bracket, .right_paren { true }
		.left_brace, .right_brace { true }
		.string_end, .interpolation_end { true }
		.semicolon, .colon, .range { args }
		.kw_else, .kw_or { args }
		else { p.declaration_start() }
	}
}

fn (mut p Parser) attribute_item(args bool, _ Parsed) Parsed {
	marker := p.start()
	current := p.current()
	kind := if args { Kind.attribute_argument } else { Kind.attribute }
	node := Node{marker, kind}
	if !args && current == .kw_if {
		condition := Node{p.start(), .attribute_condition}
		p.bump()
		expr := Expression{}
		return p.wrapped(expr, Parser.expression, condition, node, Parser.finish)
	}
	identifier := current == .identifier
	named := if args {
		identifier && p.peek() == .colon
	} else {
		identifier || current.is_keyword()
	}
	literal := current in [.string_start, .raw_string, .number]
	if !named && !literal && !args {
		p.report(.unexpected_token, .identifier)
		p.bump()
		return p.complete(marker, kind)
	}
	if !named {
		return p.call(Expression{}, Parser.expression, node, Parser.finish)
	}
	p.bump()
	match p.current() {
		.colon {
			p.bump()
			return p.call(Expression{}, Parser.expression, node, Parser.finish)
		}
		.left_paren {
			return p.call(true, Parser.attribute_group, node, Parser.finish)
		}
		else { return p.complete(marker, kind) }
	}
}
