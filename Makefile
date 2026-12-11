V ?= $(HOME)/Build/v/v
VFLAGS ?= -cc clang
BUILD := $(CURDIR)/build
export TMPDIR := $(BUILD)/tmp
export VTMP := $(BUILD)/tmp
export V3CACHE := $(BUILD)/cache
export V_MACOS_V3_NO_FALLBACK := 1
export V_C_ERROR_BUG_REPORT_DISABLED := 1

.PHONY: all check test unit integration fuzz bench fmt clean

all: | $(BUILD)/tmp
	$(V) $(VFLAGS) -o $(BUILD)/vpls .

$(BUILD)/tmp:
	mkdir -p $(BUILD)/tmp $(BUILD)/cache

check: test fuzz

test: unit integration

unit integration: export VPLS_VEXE := $(V)

unit: | $(BUILD)/tmp
	$(V) $(VFLAGS) test modules bench

integration: all
	$(V) $(VFLAGS) test tests

fuzz: | $(BUILD)/tmp
	$(V) $(VFLAGS) -cflags -O2 -o $(BUILD)/fuzz fuzz
	$(BUILD)/fuzz

bench: | $(BUILD)/tmp
	$(V) $(VFLAGS) -prod -o $(BUILD)/bench bench
	$(BUILD)/bench

fmt: | $(BUILD)/tmp
	$(V) $(VFLAGS) fmt -w main.v modules tests fuzz bench

clean:
	rm -rf $(BUILD)
