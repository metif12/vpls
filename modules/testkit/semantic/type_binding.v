module semantic

import modules.hir { Region, Index, HeaderRefs }
import modules.resolve { SourceBindings, TypeContext }
import modules.vfs { FileId }

pub struct TypeBindingModel {
pub:
	world   &resolve.World
	sources map[FileId]string
}

pub fn (m TypeBindingModel) verify(source &Region) ?int {
	bindings := m.world.bind_source(source) or { return none }
	mut names := 0
	for fragment in source.fragments {
		m.verify_sites(fragment.references, bindings)
		names += fragment.references.sites.len
	}
	assert bindings.definition_at(-1) == none
	content := m.sources[source.index.file]
	assert bindings.definition_at(content.len) == none
	return names
}

fn (m TypeBindingModel) verify_sites(refs HeaderRefs, bindings &SourceBindings) {
	for site in refs.sites {
		link := bindings.definition_at(site.selection.start) or { continue }
		assert link.source == site.selection
		m.location(link.target)
	}
}

pub fn (m TypeBindingModel) contexts(index &Index) ?(int, int) {
	mut accepted := 0
	mut rejected := 0
	for slot in 0 .. index.surface.items.len {
		owner := index.id(slot)
		context := TypeContext.from(index, owner) or {
			rejected++
			continue
		}
		assert context.index.file == index.file
		accepted++
	}
	return accepted, rejected
}

fn (m TypeBindingModel) location(target hir.DefinitionTarget) {
	source := m.sources[target.symbol.owner.file]
	range := target.range
	assert range.start >= 0 && range.end <= source.len
	assert range.start <= target.selection.start
	assert target.selection.start < target.selection.end
	assert target.selection.end <= range.end
}
