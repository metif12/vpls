module analysis

import modules.hir { BodySource, FileSource, NameSite, Registry, Span }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { Lexical, LocalCompletions }
import modules.syntax { Element }
import modules.vfs { FileId }
import strings

pub struct Completions {
	LocalCompletions
pub:
	range Span
}

struct CompletionSite {
	range  Span
	prefix string
}

pub fn (mut p Project) completions(file FileId, parsed &File, offset int,
	limit int) !Completions {
	source := p.source(file) or { return error('missing completion source') }
	if voidptr(source.view.text) != voidptr(parsed.text) {
		return error('completion snapshot mismatch')
	}
	parsed.text.position(offset, .utf8)!
	if limit <= 0 {
		return error('completion limit must be positive')
	}
	empty := Completions{ range: Span{offset, offset} }
	site := parsed.completion_site(offset) or { return empty }
	bound := p.query(file, offset)!
	if found := site.collect(bound.semantics, limit) {
		return Completions{found, site.range}
	}
	found := site.recover(bound, limit)!
	return Completions{found, site.range}
}

fn (s CompletionSite) recover(bound &BoundSource, limit int) !LocalCompletions {
	source := bound.source
	semantics := bound.semantics
	body := s.enclosing(semantics) or { return LocalCompletions{} }
	origin := semantics.index.origin(body.owner) or {
		return error('missing completion function origin')
	}
	text := source.view.text.content
	region := origin.range
	hole := 'vpls_completion'
	mut content := strings.new_builder(region.end - region.start + hole.len)
	for offset in region.start .. s.range.start {
		content.write_u8(text[offset])
	}
	content.write_string(hole)
	for offset in s.range.end .. region.end {
		content.write_u8(text[offset])
	}
	parsed := Parse.file(Lexed.new(content.str()))!
	mut registry := Registry.new(source.view.id)
	recovered := registry.source(parsed.tree)!
	start := s.range.start - region.start
	site := CompletionSite{Span{start, start}, s.prefix}
	return site.collect(recovered, limit) or { LocalCompletions{} }
}

fn (s CompletionSite) collect(source &FileSource,
	limit int) ?LocalCompletions {
	body := s.enclosing(source)?
	reference := NameSite.at(body.references, s.range.start)?
	lexical := Lexical.new(body)
	return lexical.completions(reference.id, s.prefix, limit)
}

fn (s CompletionSite) enclosing(source &FileSource) ?BodySource {
	for body in source.bodies {
		if s.range.start < body.range.start { continue }
		if s.range.end > body.range.end { continue }
		item := source.index.item(body.owner) or { continue }
		if item.kind != .function_declaration { continue }
		return body
	}
	return none
}

fn (f &File) completion_site(offset int) ?CompletionSite {
	mut token := f.completion_token(offset - 1) or {
		f.completion_token(offset)?
	}
	at_end := offset == f.text.content.len
	if token.token != .identifier && !at_end {
		token = f.completion_token(offset)?
	}
	if token.token == .identifier {
		range := Span{token.start, token.end}
		text := f.text.content
		escaped := offset > token.start && text[token.start] == `@`
		prefix := text[token.start + int(escaped)..offset]
		return CompletionSite{range, prefix}
	}
	blocked := match token.token {
		.whitespace { false }
		.line_comment, .block_comment, .shebang, .directive { true }
		.string_start, .string_text, .string_end { true }
		.raw_string, .character, .number { true }
		else { token.start < offset && offset < token.end }
	}
	if blocked { return none }
	return CompletionSite{ range: Span{offset, offset} }
}

fn (f &File) completion_token(offset int) ?Element {
	if offset < 0 { return none }
	mut walk := f.syntax.tree.root().children()
	for {
		node := walk.next() or { return none }
		if offset < node.start || offset >= node.end { continue }
		if !CompletionSite.allows(node.kind) { return none }
		if node.kind == .token { return node }
		walk = node.children()
	}
	return none
}

fn CompletionSite.allows(kind syntax.Kind) bool {
	return match kind {
		.declaration_name, .parameter_name, .attribute_list { false }
		.comptime_if, .comptime_for, .comptime_expression { false }
		.comptime_member, .comptime_block, .directive { false }
		.query_expression, .sql_expression, .asm_expression { false }
		else { true }
	}
}
