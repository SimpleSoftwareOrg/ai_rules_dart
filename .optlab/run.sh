#!/usr/bin/env bash
# Does an AOT program find its code asset when the mapping in its kernel also names other targets (Linux, ffi_example)?
source "$HEAD/.optlab/lib/driver.sh"
part mapping-aot - 700
finish
