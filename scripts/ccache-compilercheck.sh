#!/bin/sh
"$1" -v 2>&1 | sed 's:/cache/toolchain/[^/]*/:/TOOLCHAIN/:g; s:/work/toolchain/[^/]*/:/TOOLCHAIN/:g'
