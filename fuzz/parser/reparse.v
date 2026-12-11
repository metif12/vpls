module main

import modules.testkit.semantic { ItemModel }
import modules.testkit.syntax as syntaxkit { Shape }
import modules.hir { Surface }
import modules.ast { TypeRef }
import modules.syntax { Element, Kind, Tree }
import modules.text { Change }
import modules.parser { EntryPoint, Parse }
import os
import rand

struct IncrementalCase {
	entry   EntryPoint
	initial string
}

struct SyntaxSite {
	parent Kind
	node   Element
}

fn SyntaxSite.choose(tree &Tree) ?SyntaxSite {
	offset := rand.intn(tree.source.len) or { return none }
	mut parent := tree.root()
	mut path := parent.children()
	mut site := ?SyntaxSite(none)
	for depth := 1; ; depth++ {
		node := path.enclosing(offset, offset) or { break }
		if node.kind == .token { break }
		candidate := SyntaxSite{parent.kind, node}
		parent = node
		pick := rand.intn(depth) or { return none }
		if pick == 0 { site = candidate }
	}
	return site
}

fn (s SyntaxSite) role() Kind {
	if TypeRef.cast(s.node) != none { return .type_argument }
	if s.parent in [.expression_statement, .argument] {
		return .expression_list
	}
	return s.parent
}

struct Fragments {
mut:
	forms map[Kind]SearchCorpus[string]
}

fn (mut f Fragments) learn(tree &Tree) {
	mut walk := tree.walk()
	for {
		parent := walk.node() or { break }
		f.children(parent)
	}
}

fn (mut f Fragments) children(parent Element) {
	mut parts := parent.children()
	for {
		node := parts.node() or { break }
		if node.end <= node.start { continue }
		site := SyntaxSite{parent.kind, node}
		f.keep(site)
	}
}

fn (mut f Fragments) keep(site SyntaxSite) {
	node := site.node
	mut parts := node.children()
	first := parts.part() or { return }
	mut token := first
	if first.kind != .token { token = parts.token() or { first } }
	shape := u64(node.kind) << 16 | u64(first.kind) << 8 | u64(token.token)
	fragment := node.borrowed_text()
	role := site.role()
	if role !in f.forms { f.forms[role] = SearchCorpus[string]{} }
	f.forms[role].retain(shape, Witness[string]{fragment, fragment.len, 1})
}

const reparse_entries = [
	EntryPoint.file,
	.declarations,
	.expression,
	.type_expression,
]

fn (f &Fragments) initial() !IncrementalCase {
	entry := rand.element(reparse_entries)!
	role := match entry {
		.expression { Kind.expression_list }
		.type_expression { .type_argument }
		.file, .declarations { .root }
	}
	source := f.draw(role) or { '' }
	return IncrementalCase{entry, source}
}

fn (f &Fragments) draw(role Kind) ?string {
	bank := f.forms[role] or { return none }
	return bank.sample()
}

fn (mut f Fragments) edit(tree &Tree) !string {
	source := tree.source
	if rand.intn(5)! == 0 { return Campaign.mutate(source) }
	site := SyntaxSite.choose(tree) or { return Campaign.mutate(source) }
	f.keep(site)
	node := site.node
	head := source.substr_unsafe(0, node.start)
	tail := source.substr_unsafe(node.end, source.len)
	choice := rand.intn(4)!
	if choice == 0 { return head + tail }
	original := node.borrowed_text()
	donor := f.draw(site.role()) or { original }
	if choice == 1 { return head + original + '\n' + donor + tail }
	if original == donor { return Campaign.mutate(source) }
	return head + donor + tail
}

fn IncrementalCase.signature(parsed &Parse, offset int) u32 {
	mut path := parsed.tree.root().children()
	mut kind := Kind.root
	for {
		node := path.enclosing(offset, offset) or { break }
		if node.kind != .token { kind = node.kind }
	}
	context := u32(parsed.entry) << 24 | u32(kind) << 16
	issue := parsed.diagnostics[0] or { return context }
	code := u32(issue.code) + 1
	return context | code << 8 | u32(issue.expected)
}

fn IncrementalCase.verify(updated &Parse, cold &Parse) !Surface {
	source := cold.tree.source
	expected := Surface.lower(cold.tree)
	if cold.entry == .declarations {
		lowered := Surface.lower(updated.tree)
		ItemModel.compare(lowered, expected)
		assert lowered.origins == expected.origins, source
		full := EntryPoint.file.source(source)!
		complete := Surface.lower(full.tree)
		ItemModel.compare(expected, complete)
		assert expected.origins == complete.origins, source
	}
	assert Shape.same(updated.tree, cold.tree), source
	assert updated.lexical == cold.lexical, source
	assert updated.diagnostics == cold.diagnostics, source
	return expected
}

struct ReparseSearch {
	SearchCorpus[IncrementalCase]
mut:
	files     Corpus
	grammar   Fragments
	revisions parser.ParseBuffer
	cold      parser.ParseBuffer
}

fn (mut s ReparseSearch) load(path string) ! {
	if path != '' && os.is_dir(path) {
		s.files = Corpus.discover(path, '.v', '.vsh')!
		return
	}
	if path != '' {
		s.files = Corpus([path])
		return
	}
	for generate in syntax_generators {
		parsed := generate()!
		s.grammar.learn(parsed.tree)
	}
}

fn (mut s ReparseSearch) ingest(source string) !&Parse {
	parsed := s.cold.source(source, .file)!
	s.grammar.learn(parsed.tree)
	return parsed
}

fn (mut s ReparseSearch) start() !&Parse {
	if parent := s.parent() {
		return s.cold.source(parent.initial, parent.entry)
	}
	if s.files.len > 0 {
		source := os.read_file(s.files.pop())!
		return s.ingest(source)
	}
	case := s.grammar.initial()!
	return s.cold.source(case.initial, case.entry)
}

fn (mut search ReparseSearch) exercise(seed u32) ! {
	rand.seed([seed, seed >> 16])
	mut parsed := search.start()!
	mut surface := Surface.lower(parsed.tree)
	for _ in 0 .. 8 {
		before := parsed.tree.source
		source := search.grammar.edit(parsed.tree)!
		updated := search.revisions.revise(parsed, source)!
		cold := search.cold.source(source, parsed.entry)!
		expected := IncrementalCase.verify(updated, cold)!
		surface = surface.revise(parsed.tree, updated.tree)
		ItemModel.compare(surface, expected)
		assert surface.origins == expected.origins, source
		assert parsed.tree.source == before
		if before == source { continue }
		search.record(parsed, cold)
		parsed = updated
	}
}

fn (mut s ReparseSearch) record(before &Parse, after &Parse) {
	source := after.tree.source
	at := Change.between(before.tree.source, source).start
	from := IncrementalCase.signature(before, at)
	to := IncrementalCase.signature(after, at)
	feature := u64(from) << 32 | to
	witness := IncrementalCase{after.entry, source}
	sample := Witness[IncrementalCase]{witness, source.len, 1}
	if !s.retain(feature, sample) { return }
	s.grammar.learn(after.tree)
}
