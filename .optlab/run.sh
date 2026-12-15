#!/usr/bin/env bash
# R8 in a warm worker: the JVM flags of today against C1 only.
ANDROID=1; source "$HEAD/.optlab/lib/driver.sh"
part r8-cold - 1500
finish
