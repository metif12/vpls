module ast

import modules.lexer { Identifier }
import modules.text { Replacement }
import modules.syntax { Element, Tree, Walk }
import modules.sequence { sort_unique }

pub struct BuildImport {
pub:
	path  string
	guard BuildGuard
}

pub fn (left BuildImport) < (right BuildImport) bool {
	if left.path == right.path { return left.guard < right.guard }
	return left.path < right.path
}

@[heap; noinit]
pub struct ImportSummary {
pub:
	module_name string
	paths       []BuildImport
	globals     bool
}

pub fn ImportSummary.read(root Element) &ImportSummary {
	mut paths := []BuildImport{}
	mut branches := ImportBranches{}
	mut header := Imports.from(root)
	for {
		path := header.next() or { break }
		paths << branches.bind(path, path.start < header.branch_end)
	}
	name := root.module_name()
	if name == '' && paths.len == 0 && !header.globals { return no_imports }
	sort_unique(mut paths)
	return &ImportSummary{name.clone(), paths, header.globals}
}

pub fn ImportSummary.merge(files []&ImportSummary) &ImportSummary {
	first := files[0] or { return no_imports }
	if files.len == 1 { return first }
	mut name := first.module_name
	mut paths := []BuildImport{}
	mut globals := false
	for file in files {
		if file.module_name != name { name = '' }
		paths << file.paths
		globals = globals || file.globals
	}
	sort_unique(mut paths)
	return &ImportSummary{name, paths, globals}
}

pub const no_imports = &ImportSummary{}

@[noinit]
pub struct Imports {
mut:
	walk       Walk
	branch_end int
	globals    bool
}

pub fn Imports.from(root Element) Imports {
	return Imports{ walk: root.walk() }
}

pub fn (mut h Imports) next() ?ImportPath {
	for {
		node := h.walk.node()?
		if node.kind == .comptime_if {
			h.branch_end = int_max(h.branch_end, node.end)
			continue
		}
		if node.kind in [.root, .comptime_block] { continue }
		h.walk.skip_children(node)
		if node.kind == .global_declaration { h.globals = true }
		if node.kind != .import_declaration { continue }
		spec := node.lookup(.import_spec) or { continue }
		if path := ImportPath.read(spec) { return path }
	}
	return none
}

pub struct ImportPath {
	Name
}

pub fn ImportPath.at(tree &Tree, start int) ?ImportPath {
	mut walk := tree.root().children()
	for {
		node := walk.enclosing(start, start)?
		if node.kind == .import_spec { return ImportPath.read(node) }
	}
	return none
}

pub fn ImportPath.read(spec Element) ?ImportPath {
	if spec.kind != .import_spec || spec.lookup(.missing) != none {
		return none
	}
	word := Name.spelling(spec)?
	if !word.last.kind.is_word() { return none }
	source := spec.tree.source
	raw := source.substr_unsafe(word.start, word.last.end)
	if raw.contains_u8(`@`) && word.borrowed_text().contains_u8(`@`) {
		return none
	}
	return ImportPath{word}
}

pub fn (p ImportPath) rewrite(new string, mut edits []Replacement) {
	source := p.syntax.tree.source
	old := source.substr_unsafe(p.last.start, p.last.end)
	implicit := p.syntax.lookup(.import_alias) == none
	alias := implicit && old != new.all_after_last('.')
	binding := if alias { ' as ' + Identifier.escape(old) } else { '' }
	if p.last.end - p.start == p.width {
		edits << Replacement{p.start, p.last.end, new + binding}
		return
	}
	mut rest := new
	mut tokens := p.syntax.children()
	mut token := tokens.token() or { return }
	for token.end < p.last.end {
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
