#!/usr/bin/env bash
# S7: Windows, worker phases of main and #763 (S6 ran out of its section time after the timed rounds).
NORR=1 SECTIONS=shards bash "$HEAD/.optlab/runx.sh"
