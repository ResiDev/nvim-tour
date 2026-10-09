NVIM ?= nvim
FUZZ_COUNT ?= 2000

.PHONY: test smoke check fuzz

# Unit tests for the pure modules.
test:
	@$(NVIM) --headless --noplugin -u tests/minimal_init.lua -l tests/init.lua

# Prove the plugin loads and its commands exist from a bare Neovim.
smoke:
	@$(NVIM) --headless --clean -u tests/minimal_init.lua -l tests/smoke.lua
	@$(NVIM) --headless --clean -u tests/minimal_init.lua -l tests/diagram_smoke.lua
	@$(NVIM) --headless --clean -u tests/minimal_init.lua -l tests/review_smoke.lua
	@$(NVIM) --headless --clean -u tests/minimal_init.lua -l tests/map_smoke.lua

check: test smoke

# Differential test of the JS-regex-to-Vim-pattern translation, against a real
# JavaScript engine. Needs node, so it is not part of `check`; the regressions it
# has found are frozen into tests/resolve_spec.lua, which needs nothing.
fuzz:
	@command -v node >/dev/null 2>&1 \
		&& NVIM=$(NVIM) node tests/fuzz/differential.mjs $(FUZZ_COUNT) \
		|| echo 'fuzz: skipped (no node on PATH)'
