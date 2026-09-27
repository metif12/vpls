module main

import modules.ast { Children, Function }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.text { Edit, Position, Range }
import modules.vfs { FileId, Store }

fn test_typed_views_survive_replacement_close_and_reopen() {
	mut store := Store.new()
	uri := 'untitled:views'
	source := '// 😀\nfn f(x int) bool { return true }'
	id := store.open(uri, 1, source)!
	old := function_view(store, id)!
	mut parameters := old.parameters()
	parameter := parameters.next()?
	mut names := parameter.names()
	name := names.next()?
	range := Range{Position{1, 7}, Position{1, 10}}
	store.change(uri, 2, [Edit{range, 'string'}], .utf16)!
	current := function_view(store, id)!
	mut updated := current.parameters()
	assert updated.next()?.typ()?.syntax.text().trim_space() == 'string'
	assert voidptr(old.syntax.tree) != voidptr(current.syntax.tree)
	store.close(uri)!
	store.open(uri, 1, 'fn replacement() {}')!
	store.close(uri)!
	assert old.syntax.tree.source == source
	assert parameter.typ()?.syntax.text().trim_space() == 'int'
	assert name.text() == 'x'
	assert parameters.next() == none
	assert current.syntax.tree.source == source.replace('int', 'string')
}

fn function_view(store &Store, id FileId) !Function {
	view := store.view(id)!
	parsed := Parse.file(Lexed.new(view.text.content))!
	mut functions := Children.new[Function](parsed.tree.root())
	return functions.next() or { return error('expected function') }
}
