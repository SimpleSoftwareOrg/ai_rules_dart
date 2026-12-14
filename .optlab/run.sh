#!/usr/bin/env bash
# Profile mode of an Android integration test whose app is a flutter_application.
ANDROID=1; source "$HEAD/.optlab/lib/driver.sh"
part ia-profile integration-android 1500
finish
