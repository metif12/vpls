module analysis

import modules.resolve { DefinitionLink }
import modules.vfs { FileId }

pub fn (p &Project) type_definition(file FileId, offset int) ?DefinitionLink {
	link := p.definition(file, offset)?
	target := p.files[link.target.symbol.owner.file] or { return none }
	return p.world.type_definition(target.source.semantics, link)
}
