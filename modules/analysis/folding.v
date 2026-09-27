module analysis

import modules.syntax { Element }
import modules.lexer { Kind }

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

struct FoldRun {
	kind FoldingKind
mut:
	start int
	end   int
}

pub fn (f &File) folds() ![]Folding {
	mut items := []Folding{}
	mut imports := FoldRun{ kind: .imports }
	mut comments := FoldRun{ kind: .comment }
	source := f.text.content
	mut walk := f.syntax.tree.walk()
	for node in walk {
		if node.kind == .import_declaration {
			end := Folding.import_end(node)
			imports.push(source, node.start, end, mut items)
			continue
		}
		if node.kind == .token && node.token == .line_comment {
			comments.push(source, node.start, node.end, mut items)
			continue
		}
		item := Folding.from(node) or { continue }
		if f.text.is_multiline(item.start, item.end)! {
			items << item
		}
	}
	imports.finish(mut items)
	comments.finish(mut items)
	if items.len > 1 {
		items.sort(a.start < b.start)
	}
	return items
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
		closing = Folding.closing(child.token) or { continue }
		opening = child.end
	}
	return none
}

fn Folding.closing(token Kind) ?Kind {
	return match token {
		.left_brace { Kind.right_brace }
		.left_paren { .right_paren }
		.left_bracket { .right_bracket }
		.attribute_start, .gated_left_bracket { .right_bracket }
		.string_start { .string_end }
		.interpolation_start { .interpolation_end }
		else { return none }
	}
}

fn Folding.import_end(node Element) int {
	mut end := node.start
	mut walk := node.walk()
	for token in walk {
		relevant := token.kind == .token && !token.token.is_trivia()
		end = if relevant { token.end } else { end }
	}
	return end
}

fn (mut r FoldRun) push(source string, start int, end int,
	mut items []Folding) {
	if r.end > 0 && FoldRun.adjacent(source, r.end, start) {
		r.end = end
		return
	}
	r.finish(mut items)
	r.start = end
	r.end = end
}

fn (r FoldRun) finish(mut items []Folding) {
	if r.start < r.end {
		items << Folding{r.start, r.end, r.kind}
	}
}

fn FoldRun.adjacent(source string, start int, end int) bool {
	mut lines := 0
	mut offset := start
	for offset < end && source[offset] in [` `, `\t`, `\r`, `\n`] {
		byte := source[offset]
		newline := byte in [`\r`, `\n`]
		can_pair := byte == `\n` && offset > start
		paired := can_pair && source[offset - 1] == `\r`
		lines += int(newline && !paired)
		offset++
	}
	return offset == end && lines == 1
}
