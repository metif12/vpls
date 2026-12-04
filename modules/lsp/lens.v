module lsp

import modules.ast { DeclarationKind }
import modules.project { CompilerInvocation }
import modules.text { Position, Range }
import modules.vfs { FileId }

pub const resolve_runnable = 'vpls.resolveRunnable'

pub struct LensOptions {
pub:
	run       string       @[json: 'runnableCommand']
	debug     string       @[json: 'debugCommand']
	locations string       @[json: 'showReferencesCommand']
	display   LensSettings @[json: 'codeLens']
}

pub struct LensSettings {
pub:
	implementations bool = true
	references      bool = true
	reference_kinds ?[]DeclarationKind @[json: 'referenceKinds']
}

pub fn (o LensOptions) references_to(kind DeclarationKind) bool {
	if o.locations == '' || !o.display.references { return false }
	kinds := o.display.reference_kinds or { return kind != .field }
	return kind in kinds
}

pub fn (o LensOptions) runnables() bool {
	return o.run != '' || o.debug != ''
}

pub fn (o LensOptions) provider() ?ResolveProvider {
	if o.locations != '' { return ResolveProvider{true} }
	if o.runnables() { return ResolveProvider{} }
	return none
}

pub enum LensKind {
	implementation
	reference
}

pub struct LensData {
pub:
	file     FileId   @[required]
	revision u64      @[required]
	kind     LensKind @[required]
}

pub struct DeferredLens[R] {
pub:
	range R @[required]
	data  ?LensData
}

pub struct Command[T] {
pub:
	title     string
	command   string
	arguments [1]T
}

pub struct CodeLens[T] {
pub:
	range   Range
	command Command[T]
}

pub fn CodeLens.new[T](at Range, title string, id string, arg T) CodeLens[T] {
	action := Command[T]{title, id, [arg]!}
	return CodeLens[T]{at, action}
}

pub struct LensLocations {
pub:
	uri       string
	position  Position
	locations []Location
}

pub fn (targets LensLocations) lens(command string, kind LensKind,
	range Range) CodeLens[LensLocations] {
	count := targets.locations.len
	suffix := if count == 1 { '' } else { 's' }
	title := '${count} ${kind}${suffix}'
	return CodeLens.new(range, title, command, targets)
}

pub struct ExecuteCommandOptions {
pub:
	commands []string = [resolve_runnable]
}

pub struct RunnableAnchor {
pub:
	uri      string @[required]
	revision u64    @[required]
	offset   int    @[required]
}

pub struct ExecuteRunnableParams {
pub:
	command   string            @[required]
	arguments [1]RunnableAnchor @[required]
}

pub struct RunPlan {
	CompilerInvocation
pub:
	document DocumentVersion @[json: 'textDocument']
}
