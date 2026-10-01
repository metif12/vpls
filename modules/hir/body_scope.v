module hir

enum ScopeBoundary as u8 {
	inherit
	isolated
}

struct ScopeDraft {
	parent   ScopeId
	boundary ScopeId
}

struct LexicalScope {
	start    int
	end      int
	boundary ScopeId
}

fn LexicalScope.index(drafts []ScopeDraft) []LexicalScope {
	mut sizes := []int{len: drafts.len, init: 1}
	for index := drafts.len - 1; index > 0; index-- {
		parent := drafts[index].parent.index
		sizes[parent] += sizes[index]
	}
	mut next := []int{len: drafts.len}
	mut scopes := []LexicalScope{cap: drafts.len}
	for index, draft in drafts {
		parent := draft.parent.index
		start := if index == 0 { 0 } else { next[parent] }
		scopes << LexicalScope{start, start + sizes[index], draft.boundary}
		next[parent] += sizes[index]
		next[index] = start + 1
	}
	return scopes
}

fn (mut l BodyLowering) scope(parent ScopeId, boundary ScopeBoundary) ScopeId {
	id := ScopeId{l.scopes.len}
	root := match boundary {
		.inherit { l.scopes[parent.index].boundary }
		.isolated { id }
	}
	l.scopes << ScopeDraft{parent, root}
	return id
}
