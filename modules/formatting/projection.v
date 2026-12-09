module formatting

import modules.hir { Span }
import modules.lexer { Kind, Lexed, Scanner, Token }
import modules.task { Control }
import modules.text { LineEndings, Replacement, Replacements }

struct TokenStream {
	Scanner
	control Control
mut:
	index ?&Lexed
	at    int
	end   int
	ahead [256]int
}

fn (mut s TokenStream) word() Token {
	if index := s.index {
		for index.kinds[s.at] == .whitespace { s.at++ }
		return index.token(s.at)
	}
	for {
		word := s.next() or { break }
		if word.kind != .whitespace { return word }
		s.at++
	}
	return Token{.eof, s.source.len, s.source.len}
}

fn (mut s TokenStream) distance(kind Kind) !int {
	index := s.index or {
		input := Lexed.new(s.source, s.control)
		s.control.poll(0)!
		s.index = input
		input
	}
	slot := int(kind)
	mut i := int_max(s.ahead[slot], s.at)
	for i < index.kinds.len {
		s.control.poll(i)!
		if index.kinds[i] == kind { break }
		i++
	}
	s.ahead[slot] = i
	return if i == index.kinds.len { max_int } else { i - s.at }
}

fn (mut s TokenStream) accept(word Token) (Span, Span) {
	gap := Span{s.end, word.start}
	s.end = word.end
	s.at++
	return gap, Span{word.start, word.end}
}

struct Projection {
	endings LineEndings
mut:
	selection Selection
	before    TokenStream
	after     TokenStream
	edits     Replacements
	checks    []int
	split     bool
}

fn (mut p Projection) resync(old Kind, new Kind) ! {
	left := p.before.distance(new)!
	right := p.after.distance(old)!
	if left <= right { p.before.at++ }
	if right <= left { p.after.at++ }
}

fn (mut p Projection) align(control Control) ! {
	end := p.selection.regions.last().end
	mut unstable := false
	for step := 0; ; step++ {
		control.poll(step)!
		a := p.before.word()
		b := p.after.word()
		if a.kind != b.kind {
			p.resync(a.kind, b.kind)!
			unstable = true
			continue
		}
		left, old := p.before.accept(a)
		right, new := p.after.accept(b)
		word := old.text(p.before.source)
		changed := word != new.text(p.after.source)
		p.change(left, right, unstable || changed)!
		if changed { p.change(old, new, true)! }
		unstable = changed
		if a.kind == .eof { return }
		if a.end <= end { continue }
		if p.split || p.checks.len == 0 { return }
	}
}

fn (mut p Projection) change(before Span, after Span, rewrite bool) ! {
	old := before.text(p.before.source)
	new := after.text(p.after.source)
	if old == new { return }
	edit := p.endings.replacement(old, new, before.start)!
	if edit.start == edit.end && edit.text.len == 0 { return }
	sensitive := rewrite || edit.changes_lines(p.before.source)
	area := Span{edit.start, edit.end}
	if p.selection.intersection(area) != ?Span(area) {
		p.split = p.split || sensitive
		return
	}
	if sensitive { p.checks << p.edits.len }
	p.edits << edit
}

fn (mut p Projection) verify(uri string, fmt DocumentFormatter) !Replacements {
	if !p.split || p.checks.len == 0 { return p.edits }
	content := p.edits.apply(p.before.source)!
	candidate := Document{uri, content}
	control := p.before.control
	if output := fmt.format(candidate, control) {
		if output == p.after.source { return p.edits }
	}
	control.poll(0)!
	mut kept, mut start := 0, 0
	for slot in p.checks {
		kept += copy(mut p.edits[kept..], p.edits[start..slot])
		start = slot + 1
	}
	kept += copy(mut p.edits[kept..], p.edits[start..])
	p.edits.trim(kept)
	return p.edits
}
