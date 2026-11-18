#!/bin/sh
# Rebuild the README views of the CAD assembly with KiCad 10.
set -eu
cd "$(dirname "$0")"
board="$PWD/TT-Proto-Wing.kicad_pcb"
mkdir -p renders

render() {
    output=$1 side=$2 angles=$3 zoom=$4 width=$5 height=$6
    kicad-cli pcb render --quality high --background opaque \
        --side "$side" --rotate "$angles" --zoom "$zoom" \
        --width "$width" --height "$height" -o "$output" "$board"
}

render TT-Proto-Wing.png top -60,-10,-65 1.00 1720 1030
render renders/component-side.png top 0,0,0 1.00 1440 1080
render renders/pmod-side.png top 38,32,-12 0.87 1440 1080
render renders/underside.png bottom 0,0,0 1.00 1440 1080
