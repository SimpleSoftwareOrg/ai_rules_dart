#!/usr/bin/env bash
# Android release: one AOT kernel and asset bundle for all ABIs, also for apps with code assets.
ANDROID=1; source "$HEAD/.optlab/lib/driver.sh"
part abi-share3 android-abi-share-all 1000
part abi-runtime abi-share-ia 400
part tests-android android-abi-share-all 500
finish
