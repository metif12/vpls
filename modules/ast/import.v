module ast

import modules.lexer { Identifier }
import modules.text { Replacement }
import modules.syntax { Element, Walk }
import modules.sequence { sort_unique }

@[heap; noinit]
pub struct ImportSummary {
pub:
	module_name string
	paths       []string
}

pub fn ImportSummary.read(root Element) &ImportSummary {
	mut paths := []string{}
	for path in Imports.from(root) {
		paths << path.name
	}
	name := root.module_name()
	if name == '' && paths.len == 0 { return no_imports }
	sort_unique(mut paths)
	return &ImportSummary{name.clone(), paths}
}

pub fn ImportSummary.merge(files []&ImportSummary) &ImportSummary {
	first := files[0] or { return no_imports }
	if files.len == 1 { return first }
	mut name := first.module_name
	mut paths := []string{}
	for file in files {
		if file.module_name != name { name = '' }
		paths << file.paths
	}
	sort_unique(mut paths)
	return &ImportSummary{name, paths}
}

pub const no_imports = &ImportSummary{}

@[noinit]
pub struct Imports {
mut:
	walk Walk
}

pub fn Imports.from(root Element) Imports {
	return Imports{root.walk()}
}

pub fn (mut imports Imports) next() ?ImportPath {
	for {
		node := imports.walk.next()?
		if node.kind in [.root, .comptime_if, .comptime_block] { continue }
		imports.walk.skip_children(node)
		if node.kind != .import_declaration { continue }
		spec := node.lookup(.import_spec) or { continue }
		path := ImportPath.read(spec) or { continue }
		return path
	}
	return none
}

@[noinit]
pub struct ImportPath {
	spec Element
pub:
	name  string
	start int
	end   int
}

pub fn ImportPath.read(spec Element) ?ImportPath {
	if spec.kind != .import_spec || spec.lookup(.missing) != none {
		return none
	}
	word := Name.spelling(spec)?
	if !word.last.kind.is_word() { return none }
	name := word.text()
	if name.contains_u8(`@`) { return none }
	return ImportPath{spec, name, word.start, word.last.end}
}

pub fn (p ImportPath) rewrite(new string, mut edits []Replacement) {
	old := p.name.all_after_last('.')
	implicit := p.spec.lookup(.import_alias) == none
	alias := implicit && old != new.all_after_last('.')
	binding := if alias { ' as ' + Identifier.escape(old) } else { '' }
	if p.end - p.start == p.name.len {
		edits << Replacement{p.start, p.end, new + binding}
		return
	}
	mut rest := new
	mut tokens := p.spec.children()
	mut token := tokens.token() or { return }
	for token.end < p.end {
		dot := rest.index_u8(`.`)
		width := if dot < 0 { rest.len } else { int_max(dot, 1) }
		word := rest.substr_unsafe(0, width)
		rest = rest.substr_unsafe(width, rest.len)
		if !token.matches(word) {
			edits << Replacement{token.start, token.end, word}
		}
		token = tokens.token() or { return }
	}
	word := rest + binding
	if token.matches(word) { return }
	edits << Replacement{token.start, token.end, word}
}

pub struct ImportSegment {
	base   int
	suffix string
pub:
	prefix string
	start  int
	end    int
}

pub fn ImportSegment.at(decl Element, offset int) ?ImportSegment {
	mut parts := decl.children()
	keyword := parts.token()?
	if offset <= keyword.end { return none }
	spec := parts.seek(.import_spec) or {
		return ImportSegment.after(keyword, offset, '')
	}
	path := Name.spelling(spec)?
	name := path.borrowed_text()
	if name.contains_u8(`@`) { return none }
	mut last := keyword
	mut width := 0
	parts = spec.children()
	for {
		token := parts.token() or { break }
		last = token
		base := width
		width += token.end - token.start
		if token.token == .dot { continue }
		if offset < token.start || offset > token.end { continue }
		prefix := name.substr_unsafe(0, base + offset - token.start)
		suffix := name.substr_unsafe(width, name.len)
		return ImportSegment{base, suffix, prefix, token.start, token.end}
	}
	if last.token != .dot { return none }
	return ImportSegment.after(last, offset, name)
}

fn ImportSegment.after(token Element, at int, prefix string) ?ImportSegment {
	if at < token.end { return none }
	mut rest := token.tree.walk()
	rest.skip_children(token)
	for part in rest {
		if part.start >= at { break }
		if part.kind != .token { continue }
		if part.token == .block_comment && part.end <= at { continue }
		if part.token != .whitespace { return none }
		end := int_min(at, part.end)
		gap := part.tree.source.substr_unsafe(part.start, end)
		if gap.contains_any('\r\n') { return none }
	}
	return ImportSegment{prefix.len, '', prefix, at, at}
}

pub fn (s ImportSegment) insertion(path string) ?string {
	if !path.ends_with(s.suffix) { return none }
	end := path.len - s.suffix.len
	if end < s.prefix.len || end <= s.base { return none }
	return path.substr_unsafe(s.base, end)
}
