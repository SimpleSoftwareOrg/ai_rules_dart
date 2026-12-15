#!/usr/bin/env bash
# S6: Windows, the 4-shard minimum arm against main (rebuild of every module, worker phases).
SECTIONS=shards bash "$HEAD/.optlab/runx.sh"
