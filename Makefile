export TMPDIR := $(CURDIR)/.work/tmp
XSHT ?= sh $(CURDIR)/bootstrap/xsht
RUST_TOOLCHAIN ?= nightly-2026-11-09
OTHER_RUST_TOOLCHAIN ?= nightly-2026-11-13

.PHONY: runtime lint test clean

# Downloads the pinned XSH and Buildlib when they are not cached.
runtime:
	mkdir -p "$(TMPDIR)"
	$(XSHT) --version

lint: runtime
	$(XSHT) check src tests

# The tests compare Freight with the Cargo of RUST_TOOLCHAIN, then switch to OTHER_RUST_TOOLCHAIN.
# They need Linux, strace and unprivileged user namespaces, and run without a network,
# so `make runtime` must have filled the cache once.
test:
	@set -eu; \
	rustc=$$(rustup which --toolchain $(RUST_TOOLCHAIN) rustc); \
	other=$$(rustup which --toolchain $(OTHER_RUST_TOOLCHAIN) rustc); \
	cd tests; \
	FREIGHT_TOOLCHAIN="$${rustc%/bin/rustc}" FREIGHT_OTHER_TOOLCHAIN="$${other%/bin/rustc}" \
		unshare -rn $(XSHT) test --jobs 2 --timeout 600s

clean:
	@if test -L ./.work || test -L ./.work/tmp; then \
		printf '%s\n' 'make clean: ./.work/tmp must be a local directory' >&2; exit 1; \
	fi
	rm -rf -- ./.work/tmp
