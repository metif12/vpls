module resolve

import modules.hir { FileSource }

pub fn (w &World) bind_at(source &FileSource, offset int) ?TypeBindings {
	file := w.source_scope(source)?
	fragment := source.at(offset)?
	context := TypeContext.from(file.index, fragment.owner) or {
		return none
	}
	return w.bind_types(context, fragment.references)
}

fn (w &World) source_scope(source &FileSource) ?FileScope {
	file := w.files[source.index.file] or { return none }
	return if voidptr(file.index) == voidptr(source.index) {
		file
	} else {
		none
	}
}
