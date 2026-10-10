module resolve

import modules.lexer { Identifier }
import modules.hir { Import }
import modules.vfs { FileId }

@[noinit]
struct ImportEdge {
	spec        Import @[required]
	conditional bool
}

@[heap; noinit]
struct ImportScope {
	targets map[string]int
}

fn (mut f FileScope) import_item(slot int, context Context) {
	item := f.index.surface.items[slot]
	if !context.module || item.kind != .import_declaration { return }
	imported := f.index.surface.imports[slot] or {
		f.complete = false
		return
	}
	f.complete = f.complete && imported.complete
	f.imports << ImportEdge{imported, context.modifiers.has(.conditional)}
}

pub fn (w &World) qualified(file FileId, alias string, name string) Resolution {
	scope := if found := w.files[file] {
		found
	} else {
		return Resolution{ complete: false }
	}
	mut result := Resolution{ complete: scope.complete }
	qualifier := Identifier.unescape(alias)
	if qualifier.len == 0 || qualifier == '_' {
		return result
	}
	w.imported(scope, qualifier, Identifier.unescape(name), mut result)
	return result
}

fn (w &World) unqualified(file FileId, name string) Resolution {
	mut result := w.lookup(file, name)
	if !result.complete || result.definitions.len > 0 {
		return result
	}
	scope := w.files[file] or { return result }
	builtin := w.modules[scope.module].imports.targets['builtin'] or {
		result.complete = false
		return result
	}
	w.modules[builtin].symbols.collect(name, true, false, mut result)
	return result
}

fn (w &World) imported(file FileScope, alias string, name string,
	mut result Resolution) {
	qualified := alias.len > 0
	for edge in file.imports {
		if qualified && alias != edge.spec.alias { continue }
		if !qualified && name !in edge.spec.symbols { continue }
		w.exported(edge, file.module, name, mut result)
	}
}

fn (w &World) exported(edge ImportEdge, module_id int, name string,
	mut result Resolution) {
	result.complete = result.complete && !edge.conditional
	target := w.modules[module_id].imports.targets[edge.spec.path] or {
		result.complete = false
		return
	}
	w.modules[target].symbols.collect(name, true, edge.conditional, mut result)
}
