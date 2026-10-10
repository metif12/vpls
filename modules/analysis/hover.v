module analysis

import modules.hir { Span }
import modules.vfs { FileId }

@[noinit]
pub struct Hover {
	Description
pub:
	range Span
}

pub fn (mut p Project) hover(file FileId, offset int) ?Hover {
	bound := p.query(file, offset) or { return none }
	link := bound.definition_at(offset)?
	source := p.files[link.target.symbol.owner.file] or { return none }
	presentation := if source.view.id == file {
		bound.semantics.presentation(link.target.symbol)?
	} else {
		source.index.presentation(link.target.symbol)?
	}
	description := Description{source.view.text, presentation}
	return Hover{description, link.source}
}
