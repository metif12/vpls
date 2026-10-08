module project

pub enum Missing {
	directory
}

pub type Location = Directory | Missing

const missing_directory = Location(Missing.directory)

@[noinit]
pub struct Dependency {
pub:
	importer string   @[required]
	path     string   @[required]
	location Location @[required]
}

pub type ModulePath = ResolvedModule | string

@[noinit]
pub struct ResolvedModule {
	identity     string
	dependencies []Dependency
}

pub fn (p ModulePath) identity() string {
	return match p {
		string { p }
		ResolvedModule { p.identity }
	}
}

pub fn (p ModulePath) bind(modules map[string]int) !map[string]int {
	if p is string { return modules }
	resolved := p as ResolvedModule
	mut bindings := map[string]int{}
	for dependency in resolved.dependencies {
		location := dependency.location
		if location is Missing { continue }
		directory := location as Directory
		key := directory.path
		id := modules[key] or { return error('unknown import target: ${key}') }
		bindings[dependency.path] = id
	}
	return bindings
}

pub fn (p ModulePath) register[T](mut paths map[string]T, value T) ! {
	identity := p.identity()
	if identity.len == 0 || identity in paths {
		return error('module paths must be nonempty and unique')
	}
	paths[identity] = value
}
