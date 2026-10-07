module analysis

import modules.ast { Call, Function }
import modules.hir { Span, SymbolId }
import modules.vfs { FileId }

@[noinit]
pub struct CallTarget {
	symbol   SymbolId
	argument int
pub:
	source Source
}

@[noinit]
pub struct Signature {
	Description
pub:
	parameters []Span
	active     int
}

pub fn (p &Project) call(file FileId, parsed &File, offset int) ?CallTarget {
	input := p.files[file] or { return none }
	if voidptr(input.source.view.text) != voidptr(parsed.text) {
		return none
	}
	call := Call.at(parsed.syntax.tree, offset)?
	name := call.name()?
	link := p.definition(file, name.start)?
	symbol := link.target.symbol
	target := p.files[symbol.owner.file] or { return none }
	source := target.source
	if source.semantics.classify(symbol) !in [.function, .method] {
		return none
	}
	item := source.semantics.index.item(symbol.owner)?
	if item.kind !in [.function_declaration, .interface_method] {
		return none
	}
	return CallTarget{symbol, call.argument, source}
}

pub fn (c CallTarget) signature(parsed &File) !Signature {
	if voidptr(c.source.view.text) != voidptr(parsed.text) {
		return error('signature snapshot mismatch')
	}
	origin := c.source.semantics.index.origin(c.symbol.owner) or {
		return error('missing callable origin')
	}
	range := origin.range
	mut children := parsed.syntax.tree.root().children()
	for {
		node := children.next() or { break }
		if node.end <= range.start { continue }
		if node.start > range.start { break }
		if node.start == range.start && node.end == range.end {
			function := Function.cast(node) or { break }
			return c.project(function)
		}
		children = node.children()
	}
	return error('missing callable syntax')
}

fn (c CallTarget) project(function Function) !Signature {
	presentation := c.source.semantics.presentation(c.symbol) or {
		return error('missing callable presentation')
	}
	description := Description{c.source.view.text, presentation}
	base := presentation.signature.start
	mut parameters := []Span{}
	for parameter in function.parameters() {
		mut names := parameter.names()
		start := parameters.len
		for name in names {
			parameters << Span{name.start - base, name.end - base}
		}
		if parameters.len - start > 1 {
			continue
		}
		parameters.trim(start)
		node := parameter.syntax
		mut trivia := node.trivia()
		end := if tail := trivia.next() { tail.start } else { node.end }
		parameters << Span{node.start - base, end - base}
	}
	active := int_min(c.argument, parameters.len - 1)
	return Signature{description, parameters, active}
}
