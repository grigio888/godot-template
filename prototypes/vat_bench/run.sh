#!/usr/bin/env bash
# PROTOTYPE. Release-export the benchmark from a throwaway copy of the project and run it
# natively on the host GPU. Only $WORK is written.
#   TEMPLATE=/path/linux_release.x86_64 ./run.sh export|bench [args]|capture
#   GODOT: editor binary (default "godot"). WORK: absolute scratch directory.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd)
WORK=${WORK:-$ROOT/.godot/vat_bench}; P=$WORK/proj; BIN=$WORK/build/vat_bench.x86_64
GODOT=${GODOT:-godot}
case ${1:-} in
export)
  : "${TEMPLATE:?set TEMPLATE to a Linux release export template}"
  mkdir -p "$P/prototypes/vat_bench" "$P/assets/models" "$WORK/build"
  cp "$HERE"/*.gd "$HERE"/*.gdshader "$HERE"/*.tscn "$P/prototypes/vat_bench/"
  cp "$ROOT"/assets/models/player.glb{,.import} "$P/assets/models/"
  printf 'config_version=5\n\n[application]\nconfig/name="vat_bench"\nrun/main_scene="res://prototypes/vat_bench/vat_bench.tscn"\nconfig/features=PackedStringArray("4.7", "Forward Plus")\n\n[display]\nwindow/size/viewport_width=1280\nwindow/size/viewport_height=720\n' > "$P/project.godot"
  cat > "$P/export_presets.cfg" <<P
[preset.0]
name="Linux"
platform="Linux"
runnable=true
export_filter="all_resources"
export_path="$BIN"

[preset.0.options]
custom_template/release="$TEMPLATE"
binary_format/embed_pck=false
binary_format/architecture="x86_64"
texture_format/s3tc_bptc=true
P
  cp "$TEMPLATE" "$WORK/template.x86_64"; sed -i "s|custom_template/release=.*|custom_template/release=\"$WORK/template.x86_64\"|" "$P/export_presets.cfg"
  "$GODOT" --headless --path "$P" --import
  "$GODOT" --headless --path "$P" --export-release Linux "$BIN"
  ;;
bench)   shift; "$BIN" --display-driver x11 -- --mode=bench "$@" ;;
capture) shift; "$BIN" --display-driver x11 -- --mode=capture --out="$WORK/cap" "$@" ;;
*) echo "usage: $0 export|bench|capture" >&2; exit 2 ;;
esac
