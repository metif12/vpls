module main

import modules.hir { Index, Registry, Surface }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { ModuleInput, World }
import modules.testkit.semantic { ResolveModel }
import modules.vfs { FileId }
import rand

fn Campaign.resolve_index(file int, source string) !&Index {
	parsed := Parse.file(Lexed.new(source))!
	mut registry := Registry.new(FileId(file))
	return registry.update(Surface.lower(parsed.tree))
}

fn Campaign.module_resolution() ! {
	count := rand.intn(12)! + 1
	mut declarations := []string{}
	mut names := []string{}
	mut exported := []bool{}
	for index in 0 .. count {
		visible := rand.intn(2)! == 0
		prefix := if visible { 'pub ' } else { '' }
		name := 'value${index}'
		declarations << '${prefix}fn ${name}() {}'
		names << name
		exported << visible
	}
	library := Campaign.resolve_index(1, declarations.join('\n'))!
	source := 'import nested.lib as api { ${names.join(', ')} }\nfn local() {}'
	client := Campaign.resolve_index(2, source)!
	sibling := Campaign.resolve_index(3, 'fn sibling() {}')!
	lib := ModuleInput{'nested.lib', [library]}
	app := ModuleInput{'app', [client, sibling]}
	world := World.new([lib, app])!
	for slot, name in names {
		qualified := world.qualified(FileId(2), 'api', name)
		selected := world.lookup(FileId(2), name)
		assert qualified.complete && selected.complete
		assert qualified.definitions.len == int(exported[slot])
		assert selected == qualified
		assert world.lookup(FileId(3), name).definitions.len == 0
		assert world.lookup(FileId(1), name).definitions.len == 1
	}
	assert world.lookup(FileId(3), 'local').definitions.len == 1
	missing := World.new([app])!
	assert !missing.lookup(FileId(2), names[0]).complete
	mutated := Campaign.mutate(source.bytes())!.bytestr()
	recovered := Campaign.resolve_index(4, mutated)!
	broken := ModuleInput{'broken', [recovered]}
	changed := World.new([broken])!
	model := ResolveModel{recovered, changed, mutated}
	model.verify() or { return error(@FN) }
}
