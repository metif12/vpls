module analysis

import modules.hir { FileSource, Index, Registry, Span, Surface }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.text { Encoding, Range }
import modules.vfs { View }

@[noinit]
pub struct Source {
	index  &Index @[required]
	syntax ?&Parse
pub:
	view View @[required]
}

pub fn (f &File) source(view View, mut registry Registry) !Source {
	same_text := voidptr(f.text) == voidptr(view.text)
	if registry.file != view.id || !same_text {
		return error('source inputs belong to different snapshots')
	}
	index := registry.update(Surface.lower(f.syntax.tree))!
	syntax := if view.version != none { ?&Parse(f.syntax) } else { none }
	return Source{index, syntax, view}
}

pub fn (s &Source) reuse(view View) ?Source {
	same_text := voidptr(view.text) == voidptr(s.view.text)
	if view.id != s.view.id || !same_text {
		return none
	}
	if s.view.version == none && view.version != none { return none }
	syntax := if view.version != none { s.syntax } else { none }
	return Source{s.index, syntax, view}
}

fn (s Source) lower(region Span) !(Source, FileSource) {
	length := s.view.text.content.len
	if region.start < 0 || region.end < region.start || region.end > length {
		return error('query range outside source')
	}
	parsed := s.syntax or { Parse.file(Lexed.new(s.view.text.content))! }
	root := region.declaration(parsed.tree)
	source := Source{ ...s, syntax: parsed }
	return source, s.index.source(root)!
}

pub fn (s &Source) range(span Span, encoding Encoding) !Range {
	if span.start > span.end {
		return error('reversed source range')
	}
	start := s.view.text.position(span.start, encoding)!
	end := s.view.text.position(span.end, encoding)!
	return Range{start, end}
}
