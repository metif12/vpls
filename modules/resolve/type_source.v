module resolve

import modules.hir { TypeSource }

pub fn (w &World) bind_at(source &TypeSource, offset int) ?TypeBindings {
	index := if file := w.files[source.index.file] {
		file.index
	} else {
		return none
	}
	if voidptr(index) != voidptr(source.index) {
		return none
	}
	fragment := source.at(offset)?
	context := TypeContext.from(source.index, fragment.owner) or {
		return none
	}
	return w.bind_types(context, fragment.references)
}
