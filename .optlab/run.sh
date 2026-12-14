#!/usr/bin/env bash
# Android debug: kernel packed directly, signing in place, no interface jars of pinned jars.
ANDROID=1; source "$HEAD/.optlab/lib/driver.sh"
part apk-kernel-direct apk-kernel-direct 840
part apk-sign-in-place apk-sign-in-place 600
part no-ijar no-ijar 840
finish
