#!/bin/sh
# Muxes the silent render with the soundtrack and writes the web assets.
set -e
cd "$(dirname "$0")"
OUT=../public/media
ffmpeg -y -loglevel error -i silent.mp4 -i music.wav -c:v copy -af volume=-5dB -c:a aac -b:a 160k -shortest -movflags +faststart "$OUT/tinykoe.mp4"
ffmpeg -y -loglevel error -ss 12.2 -i silent.mp4 -frames:v 1 -q:v 3 "$OUT/poster.jpg"
ls -la "$OUT"
