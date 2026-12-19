.PHONY: build test unit integration package check standalone

build:
	./build.command

unit:
	swift test

integration:
	python3 Tests/run.py

test: unit integration

standalone:
	./build.command --standalone

package:
	./build.command --zip
	python3 Tests/check_bundle.py build/VidKeep.app --standalone
	python3 Tests/run.py --bundle build/VidKeep.app

check: build test
	python3 Tests/check_bundle.py build/VidKeep.app
