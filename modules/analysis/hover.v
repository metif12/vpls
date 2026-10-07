module analysis

import modules.hir { Presentation, Span }
import modules.text { Snapshot }
import modules.vfs { FileId }
import strings

@[noinit]
pub struct Hover {
	Description
pub:
	range Span
}

@[noinit]
pub struct Description {
	text         &Snapshot
	presentation Presentation
}

pub fn (p &Project) hover(file FileId, offset int) ?Hover {
	link := p.definition(file, offset)?
	target := p.files[link.target.symbol.owner.file] or { return none }
	source := target.source
	presentation := source.semantics.presentation(link.target.symbol)?
	description := Description{source.view.text, presentation}
	return Hover{description, link.source}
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
	source := h.text.content
	mut output := strings.new_builder(span.end - span.start)
	mut offset := span.start
	for offset < span.end {
		for offset < span.end && source[offset] in [` `, `\t`] {
			offset++
		}
		offset += 2
		if offset < span.end && source[offset] == ` ` {
			offset++
		}
		for offset < span.end && source[offset] != `\n` {
			output.write_u8(source[offset])
			offset++
		}
		carriage_return := source[offset - 1] == `\r`
		output.go_back(int(carriage_return))
		output.write_u8(`\n`)
		offset++
	}
	output.go_back(1)
	return output.str()
}
