module formatting

import modules.hir { Span }
import modules.lexer { Lexed }
import modules.project { LocalPath }
import modules.task { Control }
import modules.text { Replacement, Snapshot }

pub struct Document {
pub:
	uri     string @[required]
	content string @[required]
}

pub fn Document.path(uri string) ?string {
	local := LocalPath.from_uri(uri) or { return 'source.v' }
	return if local.contains('_vfmt_off') { none } else { string(local) }
}

pub interface DocumentFormatter {
	format(document Document, control Control) !string
}

pub struct Selection {
	Span
pub:
	source &Snapshot @[required]
}

fn (s Selection) accepts(edit Replacement) bool {
	if edit.start < s.start || edit.end > s.end { return false }
	return edit.start < s.end || s.end == s.source.content.len
}

pub fn (s Selection) format(uri string, driver DocumentFormatter,
	control Control) ![]Replacement {
	if s.start == s.end { return [] }
	input := Document{uri, s.source.content}
	output := driver.format(input, control)!
	control.poll(0)!
	plan := s.project(output, control)!
	if !plan.split || plan.checks.len == 0 { return plan.edits }
	candidate := Document{uri, plan.edits.apply(input.content)!}
	verified := driver.format(candidate, control) or {
		control.poll(0)!
		return plan.layout_edits()
	}
	return if verified == output { plan.edits } else { plan.layout_edits() }
}

fn (s Selection) project(output string, control Control) !EditPlan {
	change := s.source.formatted_edit(output)!
	whole := change.Replacement
	if whole.start == whole.end && whole.text.len == 0 { return EditPlan{} }
	if s.accepts(whole) { return EditPlan{ edits: [whole] } }
	if whole.end < s.start || s.end <= whole.start { return EditPlan{} }
	before := TokenStream{ Lexed: Lexed.new(s.source.content, control) }
	after := TokenStream{ Lexed: Lexed.new(output, control) }
	mut projection := Projection{
		selection: s
		endings:   change.endings
		before:    before
		after:     after
	}
	projection.align(control)!
	return projection.EditPlan
}
