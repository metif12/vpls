module project

pub struct Module[T] {
pub:
	path  ModulePath
	files []T
}

@[noinit]
pub struct ResolvedModule {
	identity string
pub:
	targets []Directory
}

pub type ModulePath = ResolvedModule | string

pub fn (p ModulePath) identity() string {
	return match p {
		string { p }
		ResolvedModule { p.identity }
	}
}

pub fn (p ModulePath) bind(modules map[string]int) !map[string]int {
	if p is string {
		return modules
	}
	resolved := p as ResolvedModule
	mut bindings := map[string]int{}
	for target in resolved.targets {
		id := modules[target.path] or {
			return error('unknown import target: ${target.path}')
		}
		bindings[target.module_path] = id
	}
	return bindings
}
