#!/bin/sh
# Builds the fast AI eyes for Linux and Windows. Only needed after changing lidar_core.c:
# the results are saved in the repo, so nobody else has to build anything.
# Uses zig as a C compiler, because it can build for both from one PC (pip install ziglang).
cd "$(dirname "$0")" || exit 1
FLAGS="-O3 -std=gnu11 -fno-math-errno -fno-trapping-math -fassociative-math -fno-signed-zeros -ffp-contract=fast
	-shared -fvisibility=hidden -Wall -Wno-unused-parameter -s"
# x86_64_v3 = any PC from about 2015 on.
python3 -m ziglang cc -target x86_64-linux-gnu.2.31 -mcpu=x86_64_v3 $FLAGS -fPIC lidar_core.c -o liblidar_core.linux.x86_64.so -lm &&
python3 -m ziglang cc -target x86_64-windows-gnu -mcpu=x86_64_v3 $FLAGS lidar_core.c -o lidar_core.windows.x86_64.dll &&
rm -f *.pdb *.lib
