module parser

import modules.syntax { Marker }
import modules.lexer { Kind, Lexed }
import modules.task { Control }

fn (p &Parse) is_import_section(source string, end int, control Control) !bool {
	if !p.clean() { return false }
	mut children := p.tree.root().children()
	mut declared := false
	for {
		node := children.node() or { break }
		if node.kind == .import_declaration { continue }
		if node.kind != .module_declaration { return false }
		declared = true
	}
	return declared || !Lexed.has_keyword(source, 'module', end, control)!
}

fn import_token(kind Kind) bool {
	return match kind {
		.kw_module, .kw_import, .kw_as, .identifier { true }
		.dot, .left_brace, .right_brace, .comma, .semicolon { true }
		else { kind.is_trivia() }
	}
}

pub fn (mut b ParseBuffer) imports(source string, control Control) !&Parse {
	end := Lexed.leading(source, import_token, control)!
	if end == source.len { return b.source(source, .declarations, control) }
	late := Lexed.has_keyword(source, 'import', end, control)!
	if !late && !Lexed.has_keyword(source, '__global', end, control)! {
		prefix := source.substr_unsafe(0, end)
		header := b.source(prefix, .declarations, control)!
		if header.is_import_section(source, end, control)! { return header }
	}
	return b.source(source, .declarations, control)
}

fn (mut p Parser) import_declaration(marker Marker) Dispatch {
	p.bump()
	p.import_spec()
	return p.statement_end(Node{marker, .import_declaration})
}

fn (mut p Parser) import_spec() {
	marker := p.builder.start()
	if !p.module_name() {
		p.builder.complete(marker, .error)
		return
	}
	for p.take(.dot) {
		if !p.module_name() {
			break
		}
	}
	if p.current() == .kw_as {
		alias := p.open()
		p.expect(.identifier)
		p.builder.complete(alias, .import_alias)
	}
	if p.current() == .left_brace {
		p.import_symbols()
	}
	p.builder.complete(marker, .import_spec)
}

fn (mut p Parser) import_symbols() {
	marker := p.open()
	for {
		closing := p.current() in [.right_brace, .eof]
		boundary := p.line_break && p.declaration_start()
		if closing || (boundary && p.peek() == .identifier) {
			break
		}
		if p.current().is_word() {
			p.bump()
			p.take(.comma)
			continue
		}
		p.report(.unexpected_token, .identifier)
		error_node := p.open()
		p.builder.complete(error_node, .error)
	}
	p.expect(.right_brace)
	p.builder.complete(marker, .import_symbols)
}

fn (mut p Parser) module_name() bool {
	boundary := p.line_break && p.declaration_start()
	word := p.current().is_word()
	if boundary || !word {
		p.expect(.identifier)
		return false
	}
	token := p.input.token(p.cursor)
	escaped := p.input.source[token.start] == `@`
	if escaped {
		p.report(.unexpected_token, .identifier)
	}
	p.bump()
	return !escaped
}
