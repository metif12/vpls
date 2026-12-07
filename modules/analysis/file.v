module analysis

import modules.syntax { Element }
import modules.lexer { Kind }
import modules.hir { Span }
import modules.vfs { FileId }
import modules.parser { Parse }
import modules.resolve { SemanticDiagnostic }
import modules.text { Snapshot }

@[noinit]
pub struct File {
pub:
	text   &Snapshot
	syntax &Parse
}

pub fn (p &Project) diagnostics(id FileId, file &File) ![]SemanticDiagnostic {
	source := p.source(id) or { return error('diagnostic source missing') }
	if voidptr(file.text) != voidptr(source.view.text) {
		return error('diagnostic source changed')
	}
	mut damaged := file.syntax.lexical.map(Span{it.start, it.end})
	damaged << file.syntax.diagnostics.map(Span{it.start, it.end})
	return p.world.diagnostics(id, file.syntax.tree.root(), mut damaged)
}

pub fn (f &File) folds() ![]Folding {
	mut query := FoldQuery{ text: f.text }
	for node in f.syntax.tree.walk() { query.visit(node)! }
	query.imports.finish(mut query.items)
	query.comments.finish(mut query.items)
	if query.items.len > 1 { query.items.sort(a.start < b.start) }
	return query.items
}

fn (f &File) rename_region(span Span) !Element {
	parsed := f.syntax
	if parsed.overlaps(span.start, span.end) {
		return error('rename requires syntax without errors')
	}
	return span.exact(parsed.tree, .function_declaration) or {
		return error('rename requires an ordinary function body')
	}
}

pub fn (f &File) selections(offsets []int) !Selections {
	if offsets.len == 0 { return Selections{} }
	root := f.syntax.tree.root()
	last := int_max(0, root.end - 1)
	mut points := []SelectionPoint{cap: offsets.len}
	mut ordered := true
	for i, offset in offsets {
		if offset < 0 || offset > root.end {
			return error('selection offset outside text')
		}
		at := int_min(offset, last)
		ordered = ordered && (i == 0 || at >= points[i - 1].offset)
		points << SelectionPoint{at, i}
	}
	if !ordered { points.sort(a.offset < b.offset) }
	mut ranges := [Selection{root.start, root.end, -1}]
	mut leaves := []int{len: points.len}
	mut walk := root.walk()
	mut at, mut parent := 0, 0
	for at < points.len {
		node := walk.next() or { break }
		if node.end <= points[at].offset {
			walk.skip_children(node)
			continue
		}
		for node.start >= ranges[parent].end {
			parent = ranges[parent].parent
		}
		outer := ranges[parent]
		distinct := node.start != outer.start || node.end != outer.end
		if distinct && node.token != .whitespace {
			ranges << Selection{node.start, node.end, parent}
			parent = ranges.len - 1
		}
		if node.kind !in [.token, .unparsed_body] { continue }
		for at < points.len {
			if points[at].offset >= node.end { break }
			leaves[points[at].index] = parent
			at++
		}
	}
	return Selections{ranges, leaves}
}

pub struct Selection {
pub:
	start  int
	end    int
	parent int = -1
}

pub struct Selections {
pub:
	ranges []Selection
	leaves []int
}

struct SelectionPoint {
	offset int
	index  int
}

pub enum FoldingKind as u8 {
	region
	comment
	imports
}

pub struct Folding {
pub:
	start int
	end   int
	kind  FoldingKind
}

pub fn (f Folding) ends_line(source string) bool {
	mut offset := f.end
	for offset < source.len && source[offset] in [` `, `\t`] {
		offset++
	}
	return offset >= source.len || source[offset] in [`\r`, `\n`]
}

fn Folding.from(node Element) ?Folding {
	if node.token == .block_comment {
		return Folding{node.start + 2, node.end, .comment}
	}
	if node.token == .raw_string {
		start, end := node.start + 2, node.end - 1
		source := node.tree.source
		if start >= end || source[start - 1] != source[end] { return none }
		return Folding{start, end, .region}
	}
	if node.kind == .token { return none }
	mut opening := -1
	mut closing := Kind.eof
	if node.kind == .asm_expression {
		first := node.lookup(.asm_body)?.lookup(.token)?
		if first.token != .left_brace { return none }
		opening, closing = first.end, .right_brace
	}
	mut tokens := node.children()
	for {
		child := tokens.token() or { return none }
		if opening >= 0 && child.token == closing {
			return Folding{opening, child.start, .region}
		}
		closing = child.token.closer() or { continue }
		opening = child.end
	}
	return none
}

fn (mut r Folding) push(source string, start int, end int,
	mut items []Folding) {
	if r.end > 0 && Folding.adjacent(source, r.end, start) {
		r = Folding{r.start, end, r.kind}
		return
	}
	r.finish(mut items)
	r = Folding{end, end, r.kind}
}

fn (r Folding) finish(mut items []Folding) {
	if r.start < r.end {
		items << r
	}
}

fn Folding.adjacent(source string, start int, end int) bool {
	gap := source.substr_unsafe(start, end)
	if gap.len == 0 { return false }
	left, right := gap.trim_indexes(' \t')
	return gap.substr_unsafe(left, right) in ['\r', '\n', '\r\n']
}

struct FoldQuery {
	text &Snapshot
mut:
	next_line int
	items     []Folding
	imports   Folding = Folding{ kind: .imports }
	comments  Folding = Folding{ kind: .comment }
}

fn (mut q FoldQuery) visit(node Element) ! {
	source := q.text.content
	if node.kind == .import_declaration {
		q.imports.push(source, node.start, node.trimmed_end(), mut q.items)
		return
	}
	if node.kind == .token && node.token == .line_comment {
		q.comments.push(source, node.start, node.end, mut q.items)
		return
	}
	single_line := node.token !in [.block_comment, .raw_string]
	if node.kind == .token && single_line { return }
	if node.start >= q.next_line { q.next_line = q.text.next_line(node.start)! }
	if node.end < q.next_line { return }
	item := Folding.from(node) or { return }
	mut line := q.next_line
	if item.start >= line { line = q.text.next_line(item.start)! }
	if item.end >= line { q.items << item }
}
