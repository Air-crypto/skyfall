# Python scripts have no dependencies outside the standard library.
PYTHON ?= python3
RUN := $(PYTHON) -B
.DEFAULT_GOAL := app
.NOTPARALLEL:
.PHONY: app build reader app-reader test test-voice test-reader replay preview timer timer-renew release clean

app:
	$(RUN) Tools/package.py

build:
	$(RUN) Tools/build.py

reader:
	$(RUN) Tools/build_reader.py

app-reader:
	$(RUN) Tools/package.py --reader

release:
	$(RUN) Tools/package.py --release
	$(RUN) Tools/release.py

test:
	$(RUN) Tests/FixtureCheck.py
	$(RUN) Tools/check.py
	$(RUN) Tests/Interface/preview.py --power

test-voice:
	$(RUN) Tools/check.py Test --pipeline

test-reader: reader
	$(RUN) Tools/check.py WorkerCheck

replay:
	$(RUN) Examples/ReplayTranscripts.py

preview:
	$(RUN) Tests/Interface/preview.py

timer:
	$(RUN) Tests/Interface/preview.py --power --wall

timer-renew:
	$(RUN) Tests/Interface/preview.py --power --wall --renew

clean:
	@test ! -L .build || { echo 'Refusing a linked build directory.'; exit 1; }
	@for mount in .build/volume-*; do if test -e "$$mount"; then echo 'Check the upstream runtime volume before cleaning.'; exit 1; fi; done
	@rm -rf -- .build
