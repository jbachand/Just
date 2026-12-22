#!/bin/bash
# AOT proof on real web SDKs: compiles every classic-script build in a folder to Just bytecode and checks that
# loading the bytecode gives the same results as loading the source (Tests/JustTests/BytecodeSDKTests.swift;
# drivers in bench/just/aot/drivers/). Prints the size / load-time table.
#   bench/just/aot/sdk_check.sh <folder of *.js>          # e.g. copies of node_modules/<pkg>/dist/*.min.js
#   JUST_AOT_SHOW=1 bench/just/aot/sdk_check.sh <folder>  # also print each transcript
set -euo pipefail
DIR=$(cd "${1:?usage: sdk_check.sh <folder of SDK .js builds>}" && pwd)
cd "$(dirname "$0")/../../.."
JUST_AOT_SDK_DIR="$DIR" swift test -c release --filter 'BytecodeSDKTests' 2>&1 | grep -v "^\[" 
