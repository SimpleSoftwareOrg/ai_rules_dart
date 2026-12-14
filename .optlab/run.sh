#!/usr/bin/env bash
# Android: one multiplexed worker on warm edits; R8 without wasted work; where the app bundle and the native symbols spend their time.
ANDROID=1; source "$HEAD/.optlab/lib/driver.sh"
part r8-lean - 900
part bundle-profile - 300
part multiplex multiplex 1400
finish
