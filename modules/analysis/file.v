module analysis

import modules.syntax { Element, Walk }
import modules.lexer { Kind }
import modules.hir { BodyBuffer, ItemId, Span }
import modules.vfs { FileId }
import modules.parser { Parse, EntryPoint }
import modules.resolve { TypeLabels, TypeMismatch }
import modules.task { Control }
import modules.sequence { partition_point }
import strings
import modules.text { Snapshot }

@[noinit]
pub struct File {
pub:
	text   &Snapshot
	syntax &Parse
}

struct FileDiagnostics {
mut:
	damaged []Span
	bodies  BodyBuffer
	labels  TypeLabels
	issues  []TypeMismatch
}

fn (mut d FileDiagnostics) visit(node Element, owner ItemId) !Span {
	for d.damaged.len > 0 {
		next := d.damaged.last()
		if next.start > node.end { break }
		if next.end >= node.start { return Span{} }
		d.damaged.delete_last()
	}
	body := d.bodies.body(node, owner) or { return Span{} }
	d.labels.check(body, d.bodies.checks, mut d.issues)!
	return body.range
}

pub fn (p &Project) type_mismatches(id FileId, file &File) ![]TypeMismatch {
	source := p.source(id) or { return error('diagnostic source missing') }
	if voidptr(file.text) != voidptr(source.view.text) {
		return error('diagnostic source changed')
	}
	index := source.index()
	control := p.world.control
	mut damaged := file.syntax.lexical.map(Span{it.start, it.end})
	damaged << file.syntax.diagnostics.map(Span{it.start, it.end})
	damaged.sort(a.start > b.start)
	mut report := FileDiagnostics{
		damaged: damaged
		bodies:  BodyBuffer.checking(control)
		labels:  TypeLabels{ world: p.world, index: index }
	}
	index.walk(file.syntax.tree.root(), control, mut report)!
	report.issues.sort(a.start < b.start)
	return report.issues
}

@[noinit]
pub struct ClosingDelimiter {
pub:
	at   int
	byte u8
}

fn (f &File) missing_delimiter(issue parser.Diagnostic, range Span) ?ClosingDelimiter {
	if issue.start < range.start || issue.start > range.end { return none }
	if issue.code != .expected_token { return none }
	byte := match issue.expected {
		.right_paren { `)` }
		.right_bracket { `]` }
		.right_brace { `}` }
		else { return none }
	}
	source := f.text.content
	mut at := issue.start
	for at > 0 {
		if source[at - 1] !in [` `, `\t`] { break }
		at--
	}
	left := at > 0 && source[at - 1] !in [`\r`, `\n`]
	if !left || issue.start == source.len { at = issue.start }
	return ClosingDelimiter{at, byte}
}

type Delimiters = []ClosingDelimiter

fn (edits Delimiters) insert(original string) string {
	mut source := strings.new_builder(original.len + edits.len)
	mut start := 0
	for edit in edits {
		source.write_string(original.substr_unsafe(start, edit.at))
		source.write_u8(edit.byte)
		start = edit.at
	}
	source.write_string(original.substr_unsafe(start, original.len))
	return source.str()
}

fn (edits Delimiters) shifted(offset int) int {
	before := fn (edit ClosingDelimiter, at int) bool { return edit.at <= at }
	return offset + partition_point(edits, offset, before)
}

pub fn (f &File) closing_delimiters(range Span, control Control) ![]ClosingDelimiter {
	mut edits := Delimiters{}
	issues := f.syntax.diagnostics
	for i, issue in issues {
		if control.checkpoint(i) { return error('request cancelled') }
		fix := f.missing_delimiter(issue, range) or { continue }
		edits << fix
	}
	if edits.len == 0 { return [] }
	revised := EntryPoint.file.source(edits.insert(f.text.content), control)!
	if revised.diagnostics.len != issues.len - edits.len { return [] }
	if revised.lexical.len != f.syntax.lexical.len { return [] }
	mut fixed := 0
	for i, old in issues {
		if control.checkpoint(i) { return error('request cancelled') }
		if f.missing_delimiter(old, range) != none {
			fixed++
			continue
		}
		issue := revised.diagnostics[i - fixed]
		if issue.code != old.code { return [] }
		if issue.expected != old.expected { return [] }
		if issue.start != old.start + fixed { return [] }
		if issue.end != old.end + fixed { return [] }
	}
	for i, old in f.syntax.lexical {
		issue := revised.lexical[i]
		if issue.code != old.code { return [] }
		if issue.start != edits.shifted(old.start) { return [] }
		if issue.end != edits.shifted(old.end) { return [] }
	}
	return edits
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
	if offsets.len == 0 {
		return Selections{}
	}
	if offsets.any(it < 0 || it > f.text.content.len) {
		return error('selection offset outside text')
	}
	mut points := []SelectionPoint{cap: offsets.len}
	mut ordered := true
	for index, offset in offsets {
		points << SelectionPoint{offset, index}
		ordered = ordered && (index == 0 || offsets[index - 1] <= offset)
	}
	if !ordered {
		points.sort(a.offset < b.offset)
	}
	root := f.syntax.tree.root()
	mut builder := SelectionBuilder{
		ranges: [Selection{root.start, root.end, -1}]
		scopes: [SelectionScope{0, root.end, root.children()}]
	}
	mut leaves := []int{len: points.len}
	for point in points {
		offset := int_min(point.offset, int_max(0, root.end - 1))
		leaves[point.index] = builder.seek(offset)
	}
	return Selections{builder.ranges, leaves}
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

struct SelectionScope {
	parent int
	end    int
mut:
	walk Walk
}

struct SelectionBuilder {
mut:
	ranges []Selection
	scopes []SelectionScope
}

fn (mut b SelectionBuilder) seek(offset int) int {
	for b.scopes.len > 1 {
		if offset < b.scopes.last().end {
			break
		}
		b.scopes.delete_last()
	}
	for {
		index := b.scopes.len - 1
		parent := b.scopes[index].parent
		node := b.scopes[index].walk.next() or { return parent }
		if node.end <= offset {
			continue
		}
		selected := b.include(node, parent)
		b.scopes << SelectionScope{selected, node.end, node.children()}
	}
}

fn (mut b SelectionBuilder) include(node Element, parent int) int {
	if node.kind == .token && node.token == .whitespace {
		return parent
	}
	outer := b.ranges[parent]
	if node.start == outer.start && node.end == outer.end {
		return parent
	}
	index := b.ranges.len
	b.ranges << Selection{node.start, node.end, parent}
	return index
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
	if node.kind != .token {
		return Folding.delimited(node)
	}
	if node.token == .block_comment {
		return Folding{node.start + 2, node.end, .comment}
	}
	if node.token != .raw_string {
		return none
	}
	source := node.tree.source
	start := node.start + 2
	end := node.end - 1
	if start >= end || source[node.start + 1] != source[end] {
		return none
	}
	return Folding{start, end, .region}
}

fn Folding.delimited(node Element) ?Folding {
	mut children := node.children()
	mut opening := -1
	mut closing := Kind.eof
	if node.kind == .asm_expression {
		body := node.lookup(.asm_body)?
		first := body.lookup(.token)?
		if first.token != .left_brace {
			return none
		}
		opening = first.end
		closing = .right_brace
	}
	for child in children {
		if child.kind != .token {
			continue
		}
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
