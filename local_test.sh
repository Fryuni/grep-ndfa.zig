#!/usr/bin/env bash

set -euo pipefail

if echo -n "apple123" | zig build run -- -E '\d'; then
  echo "Test passed: Input contains digits."
else
  echo "Test failed: Input does not contain digits."
  exit 1
fi

if echo -n "banana" | zig build run -- -E '\d'; then
  echo "Test failed: Input contains digits."
  exit 1
else
  echo "Test passed: Input does not contain digits."
fi
