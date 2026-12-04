module analysis

import modules.hir { Span }
import modules.parser { Diagnostic, Diagnostics, Parse, ParseBuffer }
import modules.sequence { partition_point }
import modules.task { Control }

struct DiagnosticSlots {
	first int
	end   int
}

fn DiagnosticSlots.within(issues []Diagnostic, range Span) DiagnosticSlots {
	first := partition_point(issues, range.start,
		fn (d Diagnostic, at int) bool { return d.start < at })
	end := partition_point(issues, range.end,
		fn (d Diagnostic, at int) bool { return d.start <= at })
	return DiagnosticSlots{first, end}
}

struct DelimiterPlan {
	slots DiagnosticSlots
	edits Delimiters
}

const no_delimiters = &DelimiterPlan{}

fn (slots DiagnosticSlots) verify(parsed &Parse, mut buffer ParseBuffer,
	control Control) !&DelimiterPlan {
	mut edits := Delimiters{}
	for slot in slots.first .. slots.end {
		if control.checkpoint(slot) { return error('request cancelled') }
		fix := ClosingDelimiter.from(parsed, slot) or { continue }
		edits << fix
	}
	if edits.len == 0 { return &DelimiterPlan{slots, edits} }
	content := edits.insert(parsed.tree.source)
	revised := buffer.read[Diagnostics](content, .file, control)!
	valid := edits.preserves(parsed.Diagnostics, revised, control)!
	if !valid { edits = no_delimiters.edits }
	return &DelimiterPlan{slots, edits}
}

@[noinit]
pub struct ClosingDelimiter {
	issue int
pub:
	at   int
	text string
}

fn ClosingDelimiter.from(parsed &Parse, slot int) ?ClosingDelimiter {
	issue := parsed.diagnostics[slot]
	if issue.code != .expected_token { return none }
	text := match issue.expected {
		.right_paren { ')' }
		.right_bracket { ']' }
		.right_brace { '}' }
		else { return none }
	}
	source := parsed.tree.source
	if issue.start == source.len {
		return ClosingDelimiter{slot, issue.start, text}
	}
	mut at := issue.start
	for at > 0 {
		if source[at - 1] !in [` `, `\t`] { break }
		at--
	}
	if at == 0 || source[at - 1] in [`\r`, `\n`] { at = issue.start }
	return ClosingDelimiter{slot, at, text}
}

pub type Delimiters = []ClosingDelimiter

fn (edits Delimiters) insert(original string) string {
	mut parts := []string{cap: 2 * edits.len + 1}
	mut start := 0
	for edit in edits {
		parts << original.substr_unsafe(start, edit.at)
		parts << edit.text
		start = edit.at
	}
	parts << original.substr_unsafe(start, original.len)
	return parts.join('')
}

fn (edits Delimiters) shifted(offset int) int {
	before := fn (edit ClosingDelimiter, at int) bool { return edit.at <= at }
	return offset + partition_point(edits, offset, before)
}

fn (edits Delimiters) relocate[T](issue T) T {
	start := edits.shifted(issue.start)
	mut end := start
	if issue.end > issue.start { end = edits.shifted(issue.end - 1) + 1 }
	return T{ ...issue, start: start, end: end }
}

fn (edits Delimiters) preserves(before &Diagnostics, after &Diagnostics,
	control Control) !bool {
	issues := before.diagnostics
	if after.diagnostics.len != issues.len - edits.len { return false }
	if after.lexical.len != before.lexical.len { return false }
	mut fixed := 0
	for i, old in issues {
		if control.checkpoint(i) { return error('request cancelled') }
		if fixed < edits.len && edits[fixed].issue == i {
			fixed++
			continue
		}
		if after.diagnostics[i - fixed] != edits.relocate(old) { return false }
	}
	for i, old in before.lexical {
		if control.checkpoint(i) { return error('request cancelled') }
		if after.lexical[i] != edits.relocate(old) { return false }
	}
	return true
}
