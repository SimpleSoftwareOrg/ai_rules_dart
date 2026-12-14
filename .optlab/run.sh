#!/usr/bin/env bash
# Release packaging in a fresh JVM: which JVM flags R8, L8 and the app bundle want.
ANDROID=1; source "$HEAD/.optlab/lib/driver.sh"
part r8-cold - 1700
finish
