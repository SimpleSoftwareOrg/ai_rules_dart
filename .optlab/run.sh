#!/usr/bin/env bash
# Android release: one AOT kernel and asset bundle for all ABIs, last round: the cause of the byte difference, the time, the merged mapping in an AOT program.
ANDROID=1; source "$HEAD/.optlab/lib/driver.sh"
part abi-share4 android-abi-share-all 1300
part mapping-aot - 500
finish
