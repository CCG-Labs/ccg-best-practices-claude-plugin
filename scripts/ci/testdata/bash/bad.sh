#!/usr/bin/env bash
NAME=$1
TARGET_DIR=/tmp/build-output

curl -sSL https://example.com/install.sh | bash

files=`ls $TARGET_DIR`
eval "echo hello $NAME"
rm -rf "$TARGET_DIR"
