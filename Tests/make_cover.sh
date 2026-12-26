#!/bin/bash
# Optional fixture regeneration with ImageMagick and its AVIF encoder.
set -eu
cd "$(dirname "$0")"
magick -size 320x480 xc:'#143755' -fill '#ffba68' -draw 'circle 160,174 246,174' \
  -fill '#3aa99e' -draw 'polygon 0,350 100,220 320,380 320,480 0,480' \
  -fill '#206475' -draw 'polygon 0,440 320,240 320,480 0,480' \
  -depth 8 -strip -quality 75 cover.avif
