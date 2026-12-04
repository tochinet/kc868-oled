#!/usr/bin/env bash
set -e
shopt -s extglob

PORT="${1:-/dev/ttyUSB0}"
ATOMVM="$HOME/Projects/AtomVM"

echo "1. Compiling Gleam..."
rm -f kc868_oled.avm
gleam build

echo "2. Packing .avm bundle..."
"$ATOMVM/build-host/tools/packbeam/packbeam" create \
  kc868_oled.avm \
  build/dev/erlang/kc868_oled/ebin/kc868_oled.beam \
  build/dev/erlang/kc868_oled/ebin/!(kc868_oled).beam \
  build/dev/erlang/gleam_stdlib/ebin/*.beam \
  build/dev/erlang/gleam_erlang/ebin/*.beam \
  "$ATOMVM/build-host/libs/gleam_avm/gleam_avm.avm" \
  "$ATOMVM/build-host/libs/avm_network/src/avm_network.avm" \
  "$ATOMVM/build-host/libs/atomvmlib.avm"

echo "3. Flashing to $PORT..."
"$HOME/.local/bin/esptool" --chip esp32 --port "$PORT" --baud 460800 \
  write-flash 0x1d0000 kc868_oled.avm

echo "Done!"

