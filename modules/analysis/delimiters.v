module analysis

import modules.text { Replacement, Replacements }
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
	edits Replacements
}

const no_delimiters = &DelimiterPlan{}

fn (slots DiagnosticSlots) verify(parsed &Parse, mut buffer ParseBuffer,
	control Control) !&DelimiterPlan {
	source := parsed.tree.source
	mut patch := DelimiterCheck{}
	for slot in slots.first .. slots.end {
		if control.checkpoint(slot) { return error('request cancelled') }
		issue := parsed.diagnostics[slot]
		fix := DelimiterCheck.insertion(issue, source) or { continue }
		patch.edits << fix
		patch.indices << slot
	}
	if patch.edits.len == 0 { return &DelimiterPlan{ slots: slots } }
	content := patch.edits.apply(source)!
	revised := buffer.read[Diagnostics](content, .file, control)!
	valid := patch.preserves(parsed.Diagnostics, revised, control)!
	if !valid { return &DelimiterPlan{ slots: slots } }
	return &DelimiterPlan{slots, patch.edits}
}

struct DelimiterCheck {
mut:
	edits   Replacements
	indices []int
}

fn DelimiterCheck.insertion(issue Diagnostic, source string) ?Replacement {
	if issue.code != .expected_token { return none }
	closer := match issue.expected {
		.right_paren { ')' }
		.right_bracket { ']' }
		.right_brace { '}' }
		else { return none }
	}
	if issue.start == source.len {
		return Replacement{issue.start, issue.start, closer}
	}
	mut at := issue.start
	for at > 0 {
		if source[at - 1] !in [` `, `\t`] { break }
		at--
	}
	if at == 0 || source[at - 1] in [`\r`, `\n`] { at = issue.start }
	return Replacement{at, at, closer}
}

fn (d &DelimiterCheck) shifted(offset int) int {
	before := fn (e Replacement, at int) bool { return e.start <= at }
	return offset + partition_point(d.edits, offset, before)
}

fn (d &DelimiterCheck) relocate[T](issue T) T {
	start := d.shifted(issue.start)
	mut end := start
	if issue.end > issue.start { end = d.shifted(issue.end - 1) + 1 }
	return T{ ...issue, start: start, end: end }
}

fn (d &DelimiterCheck) preserves(before &Diagnostics, after &Diagnostics,
	control Control) !bool {
	issues := before.diagnostics
	if after.diagnostics.len != issues.len - d.indices.len { return false }
	if after.lexical.len != before.lexical.len { return false }
	mut fixed := 0
	for i, old in issues {
		if control.checkpoint(i) { return error('request cancelled') }
		if fixed < d.indices.len && d.indices[fixed] == i {
			fixed++
			continue
		}
		if after.diagnostics[i - fixed] != d.relocate(old) { return false }
	}
	for i, old in before.lexical {
		if control.checkpoint(i) { return error('request cancelled') }
		if after.lexical[i] != d.relocate(old) { return false }
	}
	return true
}
