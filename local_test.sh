#!/usr/bin/env bash

set -euo pipefail

reset
clear

# zig test src/pattern.zig --test-runner 'test_runner.zig' --test-filter 'backreference'

zig build
./zig-out/bin/test
