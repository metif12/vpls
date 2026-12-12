module analysis

import modules.syntax { Element }
import modules.lexer { Kind }
import modules.hir { Span }
import modules.vfs { FileId }
import modules.parser { Parse }
import modules.resolve { Diagnostics }
import modules.text { Snapshot }

@[noinit]
pub struct File {
pub:
	text   &Snapshot
	syntax &Parse
}

pub fn File.from(snapshot &Snapshot, parsed &Parse) !File {
	if snapshot.content != parsed.tree.source {
		return error('syntax does not match document')
	}
	return File{snapshot, parsed}
}

pub fn (p &Project) diagnostics(id FileId, file &File,
	previous ?&Diagnostics) !&Diagnostics {
	source := p.source(id) or { return error('diagnostic source missing') }
	if voidptr(file.text) != voidptr(source.view.text) {
		return error('diagnostic source changed')
	}
	return p.world.diagnostics(id, file.syntax, previous)
}

pub fn (f &File) folds() ![]Folding {
	mut walk := f.syntax.tree.walk()
	mut imports := Folding{ kind: .imports }
	mut comments := Folding{ kind: .comment }
	mut items := []Folding{}
	mut next := 0
	for {
		node := walk.next() or { break }
		if node.kind == .import_declaration {
			imports.push(node, mut items)
			continue
		}
		if node.token == .line_comment {
			comments.push(node, mut items)
			continue
		}
		plain := node.token !in [.block_comment, .raw_string]
		if node.kind == .token && plain { continue }
		if node.start >= next { next = f.text.next_line(node.start)! }
		single := node.end <= next
		if single && !node.borrowed_text().contains_u8(`/`) {
			walk.skip_children(node)
			continue
		}
		if node.end < next { continue }
		item := Folding.from(node) or { continue }
		mut line := next
		if item.start >= line { line = f.text.next_line(item.start)! }
		if item.end >= line { items << item }
	}
	imports.finish(mut items)
	comments.finish(mut items)
	if items.len > 1 { items.sort(a.start < b.start) }
	return items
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
	mut ranges := [Selection{root.start, root.end, none}]
	mut leaves := []int{len: points.len}
	mut walk := root.walk()
	mut at, mut parent := 0, 0
	for at < points.len {
		walk.skip_siblings(points[at].offset)
		node := walk.next() or { break }
		for node.start >= ranges[parent].end {
			parent = ranges[parent].parent or { break }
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
	parent ?int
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
	mut opening := ?int(none)
	mut closing := Kind.eof
	if node.kind == .asm_expression {
		first := node.lookup(.asm_body)?.lookup(.token)?
		if first.token != .left_brace { return none }
		opening = first.end
		closing = .right_brace
	}
	mut tokens := node.children()
	for {
		child := tokens.token() or { return none }
		if opening != none && child.token == closing {
			return Folding{opening, child.start, .region}
		}
		closing = child.token.closer() or { continue }
		opening = child.end
	}
	return none
}

fn (mut r Folding) push(node Element, mut items []Folding) {
	end := if r.kind == .imports { node.trimmed_end() } else { node.end }
	if r.end > 0 && r.adjacent(node) {
		r = Folding{r.start, end, r.kind}
		return
	}
	r.finish(mut items)
	r = Folding{end, end, r.kind}
}

fn (r Folding) finish(mut items []Folding) {
	if r.start < r.end { items << r }
}

fn (r Folding) adjacent(node Element) bool {
	gap := node.tree.source.substr_unsafe(r.end, node.start)
	if gap.len == 0 { return false }
	left, right := gap.trim_indexes(' \t')
	return gap.substr_unsafe(left, right) in ['\r', '\n', '\r\n']
}
