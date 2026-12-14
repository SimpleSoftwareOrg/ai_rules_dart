#!/usr/bin/env bash
# Android release: one AOT kernel and asset bundle for all ABIs, second round (the first hit the time limit of its part).
ANDROID=1; source "$HEAD/.optlab/lib/driver.sh"
part abi-share2 android-abi-share 1300
part abi-fallback android-abi-share 400
part tests-android android-abi-share 600
finish
