module analysis

import modules.hir { LocalMatch, Presentation, Span }
import modules.text { Snapshot }

@[noinit]
pub struct Hover {
	Description
pub:
	range Span
}

@[noinit]
pub struct Resolved {
	LocalMatch
	text &Snapshot
}

pub fn (r Resolved) hover() Hover {
	return Hover{Description{r.text, r.presentation()}, r.link.source}
}

@[noinit]
pub struct Description {
	text         &Snapshot
	presentation Presentation
}

pub fn (h Description) signature() string {
	span := h.presentation.signature
	value := h.text.content[span.start..span.end]
	prefix := h.presentation.prefix
	return if prefix.len == 0 { value } else { '${prefix} ${value}' }
}

pub fn (h Description) documentation() string {
	span := h.presentation.documentation
	if span.start == span.end {
		return ''
	}
	content := h.text.content.substr_unsafe(span.start, span.end)
	lines := content.split_into_lines()
	return lines.map(it.all_after_first('//').trim_string_left(' ')).join('\n')
}
