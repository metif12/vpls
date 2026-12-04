module lsp

import modules.analysis { SourceEdit }
import modules.hir { Span }

pub type ActionKind = string

pub const quickfix = ActionKind('quickfix')
pub const organize_imports = ActionKind('source.organizeImports')
pub const fix_all = ActionKind('source.fixAll.vpls')

fn (kind ActionKind) matches(filters []string) bool {
	for parent in filters {
		if parent == '' || parent == kind { return true }
		if !kind.starts_with(parent) { continue }
		if kind[parent.len] == `.` { return true }
	}
	return false
}

pub fn (kind ActionKind) scope(selection Span, file_end int) Span {
	if kind == quickfix { return selection }
	return Span{0, file_end}
}

pub struct CodeActionCapabilities {
	literals ?LiteralCapabilities @[json: 'codeActionLiteralSupport']
	data     bool                 @[json: 'dataSupport']
	resolve  ResolveSupport       @[json: 'resolveSupport']
}

struct LiteralCapabilities {
	kinds ValueSet[string] @[json: 'codeActionKind'; required]
}

pub struct CodeActionOptions {
	ResolveProvider
pub:
	kinds []ActionKind @[json: 'codeActionKinds']
}

fn CodeActionOptions.negotiate(client &ClientCapabilities) ?CodeActionOptions {
	c := client.text_document.code_action
	values := c.literals?.kinds.value_set?
	supported := [quickfix, fix_all, organize_imports]
	kinds := supported.filter(it.matches(values))
	if kinds.len == 0 { return none }
	deferred := c.data && 'edit' in c.resolve.properties
	return CodeActionOptions{ResolveProvider{deferred}, kinds}
}

pub struct CodeActionParams {
	DocumentRangeParams
pub:
	context CodeActionContext @[required]
}

pub struct CodeActionContext {
	diagnostics []ReportedDiagnostic @[required]
	only        ?[]string
}

struct ReportedDiagnostic {
	range InputRange @[required]
}

pub fn (c CodeActionContext) requested(kinds []ActionKind) []ActionKind {
	filters := c.only or { return kinds.filter(it == quickfix) }
	return kinds.filter(it.matches(filters))
}

pub struct ActionAnchor {
pub:
	source FileAnchor @[required]
	start  int        @[required]
	end    int        @[required]
}

pub struct CodeAction {
pub:
	title string     @[required]
	kind  ActionKind @[required]
	edit  ?WorkspaceEdit
	data  ?ActionAnchor
}

pub fn (kind ActionKind) offer(fixes []SourceEdit,
	anchor ActionAnchor) ?CodeAction {
	if fixes.len == 0 { return none }
	title := match true {
		kind == organize_imports { 'Organize imports' }
		kind == fix_all { 'Insert missing closing delimiters in file' }
		fixes.len == 1 { "Insert '${fixes[0].text}'" }
		else { 'Insert missing closing delimiters' }
	}
	return CodeAction{title, kind, none, anchor}
}
