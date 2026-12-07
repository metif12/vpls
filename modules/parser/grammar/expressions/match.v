module parser

import modules.syntax { Kind, Marker }

fn (mut p Parser) match_expression(marker Marker) Dispatch {
	p.bump()
	p.take(.kw_mut)
	scoped := Scoped{marker, Scope{}}
	return p.then(head_expr, scoped, Parser.match_body)
}

fn (mut p Parser) match_body(scoped Scoped) Dispatch {
	node := Node{scoped.marker, .match_expression}
	return p.branches(node, .match_body, scoped.scope)
}

fn (mut p Parser) branches(node Node, kind Kind, scope Scope) Dispatch {
	if p.current() == .left_brace {
		p.pending << node
		return ListStart{ kind: kind, scope: scope }
	}
	p.expect(.left_brace)
	return node.resume(mut p)
}

fn (mut p Parser) match_branch(scope Scope) Dispatch {
	branch := p.builder.start()
	scoped := Scoped{branch, scope}
	if p.take(.kw_else) {
		return p.match_block(scoped)
	}
	patterns := p.builder.start()
	series := Series{ marker: patterns, kind: .match_patterns }
	return p.then(series, scoped, Parser.match_block)
}

fn (mut p Parser) match_block(scoped Scoped) Dispatch {
	node := Node{scoped.marker, .match_branch}
	if scoped.scope.site in [.file, .member] {
		p.pending << node
		return ListStart{ kind: .comptime_block, scope: scoped.scope }
	}
	return p.wrap(node, statement_block)
}

fn (mut p Parser) match_pattern() Dispatch {
	p.pending << Node{p.builder.start(), .match_pattern}
	return p.wrap(RangeTail{head_expr, .pattern}, pattern_expr)
}
