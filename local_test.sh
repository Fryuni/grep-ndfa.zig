#!/usr/bin/env bash

set -euo pipefail

zig build
zig build test
