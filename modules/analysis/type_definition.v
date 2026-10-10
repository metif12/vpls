module analysis

import modules.resolve { DefinitionLink }
import modules.vfs { FileId }

pub fn (mut p Project) type_definition(file FileId,
	offset int) ?DefinitionLink {
	bound := p.query(file, offset) or { return none }
	link := bound.definition_at(offset)?
	return p.world.type_definition(bound.semantics, link)
}
