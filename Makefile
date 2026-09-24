V ?= $(HOME)/Build/v/v
VFLAGS ?= -cc clang
BUILD := $(CURDIR)/build
export TMPDIR := $(BUILD)/tmp
export VTMP := $(BUILD)/tmp
export V3CACHE := $(BUILD)/cache
export V_MACOS_V3_NO_FALLBACK := 1
export V_C_ERROR_BUG_REPORT_DISABLED := 1

.PHONY: all check test unit integration production fuzz bench fmt clean

all: | $(BUILD)/tmp
	$(V) $(VFLAGS) -o $(BUILD)/vpl .

$(BUILD)/tmp:
	mkdir -p $(BUILD)/tmp $(BUILD)/cache

check: test fuzz production

test: unit integration

unit: | $(BUILD)/tmp
	$(V) $(VFLAGS) test modules

integration: all
	$(V) $(VFLAGS) test tests

production: | $(BUILD)/tmp
	@set -e; for test_source in modules/parser/*_test.v; do \
		test_name=$${test_source##*/}; \
		test_binary="$(BUILD)/$${test_name%.v}-prod"; \
		$(V) $(VFLAGS) -prod -o "$$test_binary" "$$test_source"; \
		"$$test_binary"; \
	done

fuzz: | $(BUILD)/tmp
	$(V) $(VFLAGS) -o $(BUILD)/fuzz fuzz
	$(BUILD)/fuzz

bench: | $(BUILD)/tmp
	$(V) $(VFLAGS) -prod -o $(BUILD)/bench bench
	$(BUILD)/bench

fmt: | $(BUILD)/tmp
	$(V) $(VFLAGS) fmt -w main.v modules tests fuzz bench

clean:
	rm -rf $(BUILD)
