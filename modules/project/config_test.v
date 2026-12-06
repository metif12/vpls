module project

import modules.testkit.io { Memory }

fn test_source_selection_separates_platform_architecture_and_backend() {
	files := [
		'common.v',
		'os_linux.c.v',
		'os_windows.v',
		'os_nix.v',
		'cpu.amd64.v',
		'cpu_arm64.v',
		'cpu.rv64.v',
		'foreign.js.v',
		'foreign.c.v',
		'foreign.native.v',
		'foreign.wasm.v',
		'common_test.v',
		'ignored.vsh',
		'ignored.v.tmp',
	]
	linux_config := BuildConfig.from_platform('linux', 'amd64')!
	expected_linux := [
		'common.v',
		'cpu.amd64.v',
		'foreign.c.v',
		'os_linux.c.v',
		'os_nix.v',
	]
	assert Memory.selected(linux_config, files)! == expected_linux
	windows := BuildConfig.from_platform('windows', 'arm64')!
	expected_windows := [
		'common.v',
		'cpu_arm64.v',
		'foreign.c.v',
		'os_windows.v',
	]
	assert Memory.selected(windows, files)! == expected_windows
	assert files[1] == 'os_linux.c.v'
	compound := ['api_linux._windows.v', 'api_windows._linux.v']
	assert Memory.selected(linux_config, compound)!.len == 0
	assert Memory.selected(windows, compound)!.len == 0
	mut mutable := ['selected.v']
	selected := Memory.selected(linux_config, mutable)!
	mutable[0] = 'changed.v'
	mutable.clear()
	assert selected == ['selected.v']
}

fn test_default_sources_depend_on_available_compatible_siblings() {
	files := [
		'a_default.v',
		'a_linux.c.v',
		'b_default.c.v',
		'b_windows.v',
		'c_default.v',
		'c_linux.js.v',
		'd_default.v',
		'd_d_linux.v',
		'name_default.part_default.v',
		'name_default.part_linux.v',
	]
	config := BuildConfig.from_platform('linux', 'amd64')!
	expected := [
		'a_linux.c.v',
		'b_default.c.v',
		'c_default.v',
		'd_default.v',
		'name_default.part_linux.v',
	]
	assert Memory.selected(config, files)! == expected
	assert Memory.selected(config, ['a_default.v'])! == ['a_default.v']
}

fn test_source_selection_excludes_unconfigured_features_and_test_inputs() {
	config := BuildConfig.from_platform('linux', 'amd64')!
	files := ['a_d_windows.v', 'b_notd_windows.v', 'c_test.v', 'd.js.v']
	assert Memory.selected(config, files)! == ['b_notd_windows.v']
}

fn test_platform_families_and_architecture_aliases() {
	files := [
		'os_android.v',
		'os_android_outside_termux.v',
		'os_termux.v',
		'os_bsd.v',
		'os_darwin.v',
		'os_ios.v',
		'cpu.aarch64.v',
		'cpu.x86_64.v',
	]
	termux := BuildConfig.from_platform('termux', 'arm64')!
	expected_termux := ['cpu.aarch64.v', 'os_android.v', 'os_termux.v']
	assert Memory.selected(termux, files)! == expected_termux
	android := BuildConfig.from_platform('android', 'arm64')!
	expected_android := [
		'cpu.aarch64.v',
		'os_android.v',
		'os_android_outside_termux.v',
	]
	assert Memory.selected(android, files)! == expected_android
	macos := BuildConfig.from_platform('macos', 'amd64')!
	expected_macos := ['cpu.x86_64.v', 'os_bsd.v', 'os_darwin.v']
	assert Memory.selected(macos, files)! == expected_macos
	ios := BuildConfig.from_platform('ios', 'arm64')!
	assert Memory.selected(ios, files)! == ['cpu.aarch64.v', 'os_ios.v']
}

fn test_backend_fallbacks_and_architecture_aliases_do_not_overlap() {
	config := BuildConfig.from_platform('plan9', 'arm32')!
	files := ['api_plan9.v', 'cpu.armv7l.v', 'cpu.powerpc.v', 'cpu.rv32.v']
	assert Memory.selected(config, files)! == ['api_plan9.v', 'cpu.armv7l.v']
}

fn test_platform_configuration_validates_both_aliases() {
	names := ['item_linux.v', 'item_windows.v', 'item_amd64.v', 'item_arm64.v']
	native := BuildConfig.from_platform('linux', 'amd64')!
	expected := Memory.selected(native, names)!
	for machine in ['amd64', 'x86_64', 'x64'] {
		config := BuildConfig.from_platform('linux', machine)!
		assert Memory.selected(config, names)! == expected
	}
	if _ := BuildConfig.from_platform('unknown', 'amd64') {
		assert false
	}
	if _ := BuildConfig.from_platform('linux', 'unknown') {
		assert false
	}
}

fn test_entry_selection_filters_kinds_before_default_overrides() {
	config := BuildConfig.from_platform('linux', 'amd64')!
	names := ['a_linux.v', 'a_default.v', 'link_linux.v', 'link_default.v']
	fs := Memory{
		directories: {
			'/src':           names
			'/src/a_linux.v': []string{}
		}
		aliases:     {
			'/src/link_linux.v': '/target.v'
		}
	}
	listing := DirectoryListing.read(fs, '/src')!
	expected := ['file:///src/a_default.v', 'file:///target.v']
	assert listing.sources(config)! == expected
}

fn test_runnables_follow_the_workspace_filesystem_and_target() {
	names := ['worker_linux_test.v', 'worker_windows_test.v', 'entry_default.v']
	mut disk := &Memory{}
	disk.directories['/src'] = names
	config := BuildConfig.from_platform('windows', 'amd64')!
	source := Discovery{ fs: disk, config: config }
	test := 'file:///src/worker_windows_test.v'
	fallback := 'file:///src/entry_default.v'
	assert source.run_file(test)!.mode == .test
	assert source.run_file(fallback)!.mode == .program
	if _ := source.run_file('file:///src/worker_linux_test.v') {
		assert false
	}
	disk.directories['/src'] << 'entry_windows.v'
	disk.aliases['/src/entry_windows.v'] = '/src/worker_windows_test.v'
	for uri in [test, fallback] {
		_ := source.run_file(uri) or { continue }
		assert false, uri
	}
}
