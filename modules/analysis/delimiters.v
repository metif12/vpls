module analysis

import modules.text { Replacement, Replacements }
import modules.hir { Span }
import modules.parser { Diagnostic, Diagnostics, Parse }
import modules.sequence { partition_point }
import modules.task { Control }

struct DiagnosticSlots {
	first int
	end   int
}

fn DiagnosticSlots.within(issues []Diagnostic, range Span) DiagnosticSlots {
	first := partition_point(issues, range.start,
		fn (issue Diagnostic, at int) bool { return issue.start < at })
	end := partition_point(issues, range.end,
		fn (issue Diagnostic, at int) bool { return issue.start <= at })
	return DiagnosticSlots{first, end}
}

fn (s DiagnosticSlots) plan(file &Parse, mut files Files) !&DelimiterPlan {
	source := file.tree.source
	mut patch := DelimiterCheck{
		before:  file.Diagnostics
		control: files.Control
	}
	for slot in s.first .. s.end {
		files.poll(slot)!
		issue := file.diagnostics[slot]
		fix := DelimiterCheck.insertion(issue, source) or { continue }
		patch.edits << fix
		patch.indices << slot
	}
	if patch.edits.len == 0 { return &DelimiterPlan{ slots: s } }
	content := patch.edits.apply(source)!
	mut buffer := files.parsing
	revised := buffer.read[Diagnostics](content, .file, files.Control)!
	valid := patch.preserves(revised)!
	if !valid { return &DelimiterPlan{ slots: s } }
	return &DelimiterPlan{s, patch.edits}
}

struct DelimiterPlan {
	slots DiagnosticSlots
	edits Replacements
}

const no_delimiters = &DelimiterPlan{}

struct DelimiterCheck {
	before  Diagnostics
	control Control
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
	before := fn (edit Replacement, at int) bool { return edit.start <= at }
	return offset + partition_point(d.edits, offset, before)
}

fn (d &DelimiterCheck) relocate[T](issue T) T {
	start := d.shifted(issue.start)
	mut end := start
	if issue.end > issue.start { end = d.shifted(issue.end - 1) + 1 }
	return T{ ...issue, start: start, end: end }
}

fn (d &DelimiterCheck) preserves(after &Diagnostics) !bool {
	before := d.before
	issues := before.diagnostics
	if after.diagnostics.len != issues.len - d.indices.len { return false }
	if after.lexical.len != before.lexical.len { return false }
	mut fixed := 0
	for i, old in issues {
		d.control.poll(i)!
		if fixed < d.indices.len && d.indices[fixed] == i {
			fixed++
			continue
		}
		if after.diagnostics[i - fixed] != d.relocate(old) { return false }
	}
	for i, old in before.lexical {
		d.control.poll(i)!
		if after.lexical[i] != d.relocate(old) { return false }
	}
	return true
}
