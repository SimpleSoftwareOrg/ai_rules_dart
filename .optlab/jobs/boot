#!/usr/bin/env bash
# Android integration tests: a cold emulator boot per test against a saved snapshot; then the whole test.
ANDROID=1; source "$HEAD/.optlab/lib/driver.sh"
part android-boot - 900
part android-test-time - 1300
finish
