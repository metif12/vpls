module main

import modules.analysis { File, Outline, Symbol }
import modules.lexer { Lexed }
import modules.testkit.semantic { ItemModel }
import modules.testkit.syntax as syntaxkit { Shape }
import modules.hir { Surface }
import modules.ast { TypeRef }
import modules.syntax { Element, Kind, Tree }
import modules.text { Change, Snapshot }
import modules.parser { EntryPoint, Parse }
import json2
import os
import rand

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

fn (mut f Fragments) generate() ! {
	for generate in syntax_generators {
		parsed := generate()!
		source := f.edit(parsed.tree)!
		Campaign.parse_source(Lexed.new(source))!
	}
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

const reparse_entries = [
	EntryPoint.file,
	.declarations,
	.expression,
	.type_expression,
]

struct IncrementalCase {
	entry   EntryPoint
	initial string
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

struct EditDocument {
	input &EditSequence
	slot  int
	steps []u8
}

fn (doc EditDocument) reproduces(failure IError) bool {
	mut input := doc.input
	input.steps[doc.slot] = doc.steps
	return input.reproduces(failure)
}

struct EditSequence {
	entry EntryPoint @[required]
mut:
	steps [][]u8 @[required]
}

fn (mut input EditSequence) shrink(failure IError) {
	for slot in 0 .. input.steps.len {
		doc := EditDocument{input, slot, input.steps[slot]}
		input.steps[slot] = Campaign.minimize(doc, failure).steps
	}
}

fn EditSequence.save(entry EntryPoint, edits []string, err IError) IError {
	sequence := EditSequence{entry, edits.map(it.bytes())}
	return Campaign.reproduction('reparse', sequence, err)
}

fn EditSequence.replay(path string) ! {
	input := json2.decode[EditSequence](os.read_file(path)!)!
	input.run()!
}

fn (input EditSequence) reproduces(failure IError) bool {
	input.run() or { return err.msg() == failure.msg() }
	return false
}

fn (input EditSequence) run() ! {
	mut search := ReparseSearch{}
	first := input.steps[0] or { return error('empty edit sequence') }
	initial := first.bytestr()
	parsed := search.cold.source(initial, input.entry)!
	mut revision := Revision{parsed, Surface.lower(parsed.tree)}
	if input.steps.len == 1 { search.revise(revision, initial)! }
	for source in input.steps[1..] {
		revision = search.revise(revision, source.bytestr())!
	}
}

struct Revision {
	parse   &Parse
	surface Surface
}

fn (r Revision) symbols(other &Parse) ![]Symbol {
	ItemModel.compare(Surface.lower(other.tree), r.surface)!
	full := r.parse.entry == .file
	parsed := if full { r.parse } else { other }
	declared := if full { other } else { r.parse }
	symbols := Outline.read(parsed.tree)!.items
	if Outline.read(declared.tree)!.items != symbols {
		return error('outline symbols')
	}
	return symbols
}

fn (r Revision) inspect(other &Parse) ! {
	symbols := r.symbols(other)!
	parsed := if r.parse.entry == .file { r.parse } else { other }
	snapshot := Snapshot.new(parsed.tree.source) or { return }
	doc := DocumentCheck{File.from(snapshot, parsed)!}
	doc.validate_symbols(symbols)!
	doc.folds()!
	doc.selections()!
}

struct ReparseSearch {
	SearchCorpus[IncrementalCase]
mut:
	files     Corpus
	grammar   Fragments
	revisions parser.ParseBuffer
	cold      parser.ParseBuffer
}

fn (mut s ReparseSearch) revise(prior Revision, source string) !Revision {
	old := prior.parse
	before := old.tree.source
	updated := s.revisions.revise(old, source)!
	cold := s.cold.source(source, old.entry)!
	if !Shape.same(updated.tree, cold.tree) { return error('syntax tree') }
	if updated.lexical != cold.lexical { return error('lexer issues') }
	if updated.diagnostics != cold.diagnostics {
		return error('parser diagnostics')
	}
	surface := prior.surface.revise(old.tree, updated.tree)
	ItemModel.compare(surface, Surface.lower(cold.tree))!
	if old.tree.source != before { return error('modified previous tree') }
	revision := Revision{updated, surface}
	counterpart := match old.entry {
		.file { EntryPoint.declarations }
		.declarations { EntryPoint.file }
		else { return revision }
	}
	revision.inspect(s.cold.source(source, counterpart)!)!
	return revision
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

fn (mut s ReparseSearch) exercise(seed u32) ! {
	rand.seed([seed, seed >> 16])
	initial := s.start()!
	mut current := Revision{initial, Surface.lower(initial.tree)}
	mut edits := [initial.tree.source]
	for _ in 0 .. 8 {
		before := current.parse
		source := s.grammar.edit(before.tree)!
		edits << source
		current = s.revise(current, source) or {
			return EditSequence.save(initial.entry, edits, err)
		}
		if before.tree.source != source { s.record(before, current.parse) }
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
