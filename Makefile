NVIM ?= nvim

.PHONY: test smoke check

# Unit tests for the pure modules.
test:
	@$(NVIM) --headless --noplugin -u tests/minimal_init.lua -l tests/init.lua

# Prove the plugin loads and its commands exist from a bare Neovim.
smoke:
	@$(NVIM) --headless --clean -u tests/minimal_init.lua -l tests/smoke.lua

check: test smoke
