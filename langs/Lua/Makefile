.PHONY: build test test-generate check-samples check-verify check-cli check check-fast \
        format format-check gen-externs externs-check

cli := $(abspath ../../.lake/build/bin/leanfran)

build:
	lake --dir ../.. build leanfran
	lake build

check: check-fast check-verify check-samples check-cli
check-fast: build format-check externs-check test
test: test-generate

test-generate: build
	bash ../../maint/test-generate.sh $(cli) lua
	bash ../../maint/Lua/test-native.sh $(cli)
	bash ../../maint/Lua/test-project.sh $(cli)

check-verify: build
	python3 ../../maint/Lua/test-verify.py $(cli)

check-samples: build
	$(MAKE) -C samples test verify

check-cli: build
	bash ../../maint/test-host.sh $(cli) lua
	$(cli) --lang lua --help
	$(cli) --lang lua module generate --help

python_sources := support/host.py ../../maint/Lua/test-verify.py

format:
	ruff format $(python_sources)

format-check:
	ruff format --check $(python_sources)
	ruff check $(python_sources)

gen-externs externs-check:
