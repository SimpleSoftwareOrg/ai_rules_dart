#!/usr/bin/env bash
# Warm debug APK: sign in place (time), and the tests of sign in place together with the kernel packed directly.
ANDROID=1; source "$HEAD/.optlab/lib/driver.sh"
part apk-sign-in-place apk-sign-in-place 900
part apk-warm-emulator apk-warm 400
part tests-android apk-warm 600
finish
