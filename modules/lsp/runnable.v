module lsp

import modules.project { CompilerInvocation }
import modules.text { Range }

pub const resolve_runnable = 'vpls.resolveRunnable'

struct RunnableOptions {
pub:
	command string @[json: 'runnableCommand']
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

pub struct RunnableCommand {
pub:
	title     string
	command   string
	arguments [1]RunnableAnchor
}

pub struct CodeLens {
pub:
	range   Range
	command RunnableCommand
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
