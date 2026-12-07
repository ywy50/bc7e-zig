#!/bin/sh
# ImageMagick 6 (Ubuntu and other Debian-based hosts) installs `convert` and
# `identify`. ImageMagick 7 installs `magick`, which those scripts call.
# Source this after `set -eu`. It does not exit when neither tool exists;
# a caller that requires one checks `have_imagemagick`.
have_imagemagick() {
    command -v magick >/dev/null 2>&1 || command -v convert >/dev/null 2>&1
}

if ! command -v magick >/dev/null 2>&1 && command -v convert >/dev/null 2>&1; then
    magick() {
        if [ "${1-}" = identify ]; then
            shift
            command identify "$@"
        else
            command convert "$@"
        fi
    }
fi
