module formatting

import modules.hir { Span }
import modules.lexer { Kind, Lexed, Token }
import modules.task { Control }
import modules.text { LineEndings, Replacement, Replacements }

struct TokenStream {
	Lexed
mut:
	at    int
	end   int
	ahead [256]int
}

fn (mut s TokenStream) word() Token {
	for s.kinds[s.at] == .whitespace { s.at++ }
	return s.token(s.at)
}

fn (mut s TokenStream) distance(kind Kind) !int {
	slot := int(kind)
	mut i := int_max(s.ahead[slot], s.at)
	for i < s.kinds.len {
		if s.control.checkpoint(i) { return error('request cancelled') }
		if s.kinds[i] == kind { break }
		i++
	}
	s.ahead[slot] = i
	return if i == s.kinds.len { max_int } else { i - s.at }
}

fn (mut s TokenStream) accept(word Token) Span {
	gap := Span{s.end, word.start}
	s.end = word.end
	s.at++
	return gap
}

struct EditPlan {
mut:
	edits  Replacements
	checks []int
	split  bool
}

struct Projection {
	EditPlan
	selection Selection
	endings   LineEndings
mut:
	before TokenStream
	after  TokenStream
}

fn (mut p Projection) resync(old Kind, new Kind) ! {
	left := p.before.distance(new)!
	right := p.after.distance(old)!
	if left <= right { p.before.at++ }
	if right <= left { p.after.at++ }
}

fn (mut p Projection) align(control Control) ! {
	mut unstable := false
	for step := 0; ; step++ {
		if control.checkpoint(step) { return error('request cancelled') }
		a := p.before.word()
		b := p.after.word()
		if a.kind != b.kind {
			p.resync(a.kind, b.kind)!
			unstable = true
			continue
		}
		old := Span{a.start, a.end}
		new := Span{b.start, b.end}
		word := old.text(p.before.source)
		changed := word != new.text(p.after.source)
		left := p.before.accept(a)
		right := p.after.accept(b)
		p.change(left, right, unstable || changed)!
		if changed { p.change(old, new, true)! }
		unstable = changed
		if a.kind == .eof { return }
		if a.end <= p.selection.end { continue }
		if p.split || p.checks.len == 0 { return }
	}
}

fn (mut p Projection) change(before Span, after Span, rewrite bool) ! {
	if p.split && before.end < p.selection.start { return }
	if p.split && before.start > p.selection.end { return }
	old := before.text(p.before.source)
	new := after.text(p.after.source)
	if old == new { return }
	edit := p.endings.replacement(old, new, before.start)!
	if edit.start == edit.end && edit.text.len == 0 { return }
	sensitive := rewrite || edit.changes_lines(p.before.source)
	if !p.selection.accepts(edit) {
		p.split = p.split || sensitive
		return
	}
	if sensitive { p.checks << p.edits.len }
	p.edits << edit
}

fn (p &EditPlan) layout_edits() []Replacement {
	mut edits := []Replacement{cap: p.edits.len - p.checks.len}
	mut first := 0
	for slot in p.checks {
		edits << p.edits[first..slot]
		first = slot + 1
	}
	edits << p.edits[first..]
	return edits
}
