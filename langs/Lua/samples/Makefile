.PHONY: test verify

cli := $(abspath ../../../.lake/build/bin/leanfran)

test:
	cd width && lua -E -e 'assert(dofile("width.lua")(8, 3) == 3)'

verify:
	cd width && $(cli) --lang lua check --require proved
	cd width && $(cli) --lang lua status --require proved
	git diff --exit-code -- width/leanfran.lock width/leanfran.manifest.json width/leanfran_lua.lua
