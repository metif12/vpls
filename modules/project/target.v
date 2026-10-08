module project

pub enum OperatingSystem {
	linux
	windows
	macos
	android
	termux
	ios
	freebsd
	openbsd
	netbsd
	dragonfly
	solaris
	qnx
	haiku
	serenity
	vinix
	plan9
	wasm32_emscripten
}

pub enum Architecture {
	amd64
	arm64
	x86
	arm32
	riscv32
	riscv64
	ppc
	ppc64
	ppc64le
	s390x
	loongarch64
	sparc64
	wasm32
}

pub enum Backend {
	c
	js
	native
	wasm
}

pub enum SourceKind {
	library
	test
}

const platforms = {
	'linux':                  OperatingSystem.linux
	'windows':                OperatingSystem.windows
	'macos':                  OperatingSystem.macos
	'darwin':                 OperatingSystem.macos
	'android_outside_termux': OperatingSystem.android
	'termux':                 OperatingSystem.termux
	'ios':                    OperatingSystem.ios
	'freebsd':                OperatingSystem.freebsd
	'openbsd':                OperatingSystem.openbsd
	'netbsd':                 OperatingSystem.netbsd
	'dragonfly':              OperatingSystem.dragonfly
	'solaris':                OperatingSystem.solaris
	'qnx':                    OperatingSystem.qnx
	'haiku':                  OperatingSystem.haiku
	'serenity':               OperatingSystem.serenity
	'vinix':                  OperatingSystem.vinix
	'plan9':                  OperatingSystem.plan9
	'wasm32_emscripten':      OperatingSystem.wasm32_emscripten
}

const architectures = {
	'amd64':       Architecture.amd64
	'x64':         Architecture.amd64
	'x86_64':      Architecture.amd64
	'arm64':       Architecture.arm64
	'aarch64':     Architecture.arm64
	'x86':         Architecture.x86
	'i386':        Architecture.x86
	'i486':        Architecture.x86
	'i586':        Architecture.x86
	'i686':        Architecture.x86
	'x32':         Architecture.x86
	'x86_32':      Architecture.x86
	'ia-32':       Architecture.x86
	'ia32':        Architecture.x86
	'arm32':       Architecture.arm32
	'aarch32':     Architecture.arm32
	'arm':         Architecture.arm32
	'armv7':       Architecture.arm32
	'armv7l':      Architecture.arm32
	'rv32':        Architecture.riscv32
	'riscv32':     Architecture.riscv32
	'risc-v32':    Architecture.riscv32
	'rv64':        Architecture.riscv64
	'riscv64':     Architecture.riscv64
	'risc-v64':    Architecture.riscv64
	'risc-v':      Architecture.riscv64
	'riscv':       Architecture.riscv64
	'ppc':         Architecture.ppc
	'ppc32':       Architecture.ppc
	'powerpc':     Architecture.ppc
	'ppc64':       Architecture.ppc64
	'ppc64le':     Architecture.ppc64le
	's390x':       Architecture.s390x
	'loongarch64': Architecture.loongarch64
	'sparc64':     Architecture.sparc64
	'wasm32':      Architecture.wasm32
}

fn (arch Architecture) markers() []string {
	aliases := architectures.keys()
	names := aliases.filter(architectures[it] != arch)
	mut markers := names.map('_${it}.')
	markers << names.map('.${it}.')
	if arch != .wasm32 {
		markers << '_wasm.'
	}
	return markers
}

fn (target OperatingSystem) platform_rules() []Suffix {
	bsd := match target {
		.macos, .freebsd, .openbsd, .netbsd, .dragonfly { true }
		else { false }
	}
	families := {
		'bsd':     bsd
		'nix':     target != .windows
		'android': target in [.android, .termux]
	}
	mut rules := []Suffix{cap: platforms.len + families.len}
	for name, platform in platforms {
		rules << Suffix{'_${name}.', platform == target}
	}
	for name, enabled in families {
		rules << Suffix{'_${name}.', enabled}
	}
	rules.sort(a.marker.len > b.marker.len)
	return rules
}

pub fn BuildConfig.from_platform(system string, machine string) !BuildConfig {
	target := platforms[system] or {
		return error('unsupported platform: ${system}')
	}
	arch := architectures[machine] or {
		return error('unsupported architecture: ${machine}')
	}
	return BuildConfig.new(target, arch)
}
