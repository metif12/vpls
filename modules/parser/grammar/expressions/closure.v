module parser

import modules.syntax { Kind, Marker }
import modules.lexer

fn (mut p Parser) function_expression(marker Marker) Dispatch {
	node := Node{marker, .function_expression}
	if p.current() == .left_bracket {
		bindings := p.open()
		p.bindings(Node{bindings, .closure_bindings})
	}
	return p.function_generics(node)
}

fn (mut p Parser) bindings(node Node) {
	closure := node.kind == .closure_bindings
	closing := if closure { lexer.Kind.right_bracket } else { .pipe }
	kind := if closure { Kind.closure_binding } else { .lambda_parameter }
	mut required := false
	for !p.binding_boundary(closure) {
		marker := p.builder.start()
		cursor := p.cursor
		p.take(.kw_mut)
		shared := p.current() == .kw_shared && p.peek() == .identifier
		if closure && (shared || p.current() == .kw_atomic) {
			p.bump()
		}
		current := p.current()
		named := current == .identifier || (closure && current == .kw_shared)
		if !named {
			p.expect(.identifier)
		}
		if named || p.cursor == cursor {
			p.bump()
		}
		p.builder.complete(marker, kind)
		required = false
		if p.binding_boundary(closure) {
			break
		}
		p.expect(.comma)
		required = true
		p.progress(cursor)
	}
	if !closure && required && p.current() == closing {
		p.expect(.identifier)
	}
	p.expect(closing)
	p.builder.complete(node.marker, node.kind)
}

fn (mut p Parser) binding_boundary(closure bool) bool {
	return match p.current() {
		.left_brace, .right_brace, .right_paren, .right_bracket { true }
		.string_end, .interpolation_end, .eof, .semicolon, .kw_else { true }
		.left_paren, .colon, .kw_or { closure }
		.pipe { !closure }
		else { p.declaration_start() }
	}
}

fn (mut p Parser) lambda_expression(marker Marker) Dispatch {
	parameters := p.builder.start()
	empty := p.current() == .logical_or
	p.bump()
	if empty {
		p.builder.complete(parameters, .lambda_parameters)
	} else {
		p.bindings(Node{parameters, .lambda_parameters})
	}
	if p.current() == .left_brace {
		return p.wrap(Node{marker, .lambda_expression}, statement_block)
	}
	return p.wrap(Node{marker, .lambda_expression}, line_expr)
}
