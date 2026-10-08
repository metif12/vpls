module project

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
	linux_config := BuildConfig.new(.linux, .amd64)
	expected_linux := [
		'common.v',
		'cpu.amd64.v',
		'foreign.c.v',
		'os_linux.c.v',
		'os_nix.v',
	]
	assert linux_config.select(files) == expected_linux
	windows := BuildConfig.new(.windows, .arm64, backend: .js)
	expected_windows := [
		'common.v',
		'cpu_arm64.v',
		'foreign.js.v',
		'os_windows.v',
	]
	assert windows.select(files) == expected_windows
	assert files[1] == 'os_linux.c.v'
	compound := ['api_linux._windows.v', 'api_windows._linux.v']
	assert linux_config.select(compound).len == 0
	assert windows.select(compound).len == 0
	mut mutable := ['selected.v']
	selected := linux_config.select(mutable)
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
	config := BuildConfig.new(.linux, .amd64, defines: ['linux'])
	expected := [
		'a_linux.c.v',
		'b_default.c.v',
		'c_default.v',
		'd_d_linux.v',
		'd_default.v',
		'name_default.part_linux.v',
	]
	assert config.select(files) == expected
	assert config.select(['a_default.v']) == ['a_default.v']
}

fn test_define_suffix_owns_platform_words_and_configuration_is_owned() {
	mut defines := ['windows', 'arm64', 'feature']
	config := BuildConfig.new(.linux, .amd64, defines: defines)
	defines.clear()
	files := [
		'a_d_windows.v',
		'b_d_arm64.c.v',
		'c_notd_feature.v',
		'd_notd_absent.v',
		'e_d_absent.v',
		'f_d_feature.js.v',
		'g_d_.v',
	]
	expected := ['a_d_windows.v', 'b_d_arm64.c.v', 'd_notd_absent.v']
	assert config.select(files) == expected
}

fn test_test_selection_preserves_platform_and_architecture_constraints() {
	files := [
		'a.v',
		'a_test.v',
		'b_linux_test.c.v',
		'c_windows_test.v',
		'd_test.arm64.v',
		'e_test.amd64.v',
		'f_d_feature_test.v',
		'g_notd_feature_test.v',
		'h_test.js.v',
		'i.js_test.v',
	]
	options := BuildOptions{
		defines: ['feature']
		kind:    .test
	}
	config := BuildConfig.new(.linux, .amd64, options)
	expected := [
		'a_test.v',
		'b_linux_test.c.v',
		'e_test.amd64.v',
		'f_d_feature_test.v',
	]
	assert config.select(files) == expected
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
	termux := BuildConfig.new(.termux, .arm64)
	expected_termux := ['cpu.aarch64.v', 'os_android.v', 'os_termux.v']
	assert termux.select(files) == expected_termux
	android := BuildConfig.new(.android, .arm64)
	expected_android := [
		'cpu.aarch64.v',
		'os_android.v',
		'os_android_outside_termux.v',
	]
	assert android.select(files) == expected_android
	macos := BuildConfig.new(.macos, .amd64)
	expected_macos := ['cpu.x86_64.v', 'os_bsd.v', 'os_darwin.v']
	assert macos.select(files) == expected_macos
	ios := BuildConfig.new(.ios, .arm64)
	assert ios.select(files) == ['cpu.aarch64.v', 'os_ios.v']
}

fn test_backend_fallbacks_and_architecture_aliases_do_not_overlap() {
	for backend in [Backend.c, .js, .native, .wasm] {
		config := BuildConfig.new(.linux, .amd64, backend: backend)
		specific := 'api_linux.${backend}.v'
		files := ['api_default.${backend}.v', specific, 'api_wasm.v']
		assert config.select(files) == [specific]
	}
	config := BuildConfig.new(.plan9, .arm32)
	files := ['api_plan9.v', 'cpu.armv7l.v', 'cpu.powerpc.v', 'cpu.rv32.v']
	assert config.select(files) == ['api_plan9.v', 'cpu.armv7l.v']
}

fn test_platform_configuration_validates_both_aliases() {
	names := ['item_linux.v', 'item_windows.v', 'item_amd64.v', 'item_arm64.v']
	expected := BuildConfig.new(.linux, .amd64).select(names)
	for machine in ['amd64', 'x86_64', 'x64'] {
		config := BuildConfig.from_platform('linux', machine)!
		assert config.select(names) == expected
	}
	if _ := BuildConfig.from_platform('unknown', 'amd64') {
		assert false
	}
	if _ := BuildConfig.from_platform('linux', 'unknown') {
		assert false
	}
}

fn test_entry_selection_filters_kinds_before_default_overrides() {
	config := BuildConfig.new(.linux, .amd64)
	entries := [
		Entry{'item_linux.v', .directory},
		Entry{'item_default.v', .file},
		Entry{'linked_linux.v', .link},
		Entry{'linked_default.v', .file},
		Entry{'other_linux.v', .other},
		Entry{'unused_windows.v', .file},
	]
	expected := ['item_default.v', 'linked_linux.v']
	assert config.select(entries) == expected
}
