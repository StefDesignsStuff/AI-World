#!/bin/sh
# Builds the fast AI eyes (only needed after changing lidar_core.c). Needs gcc.
# The result is saved in the repo, so nobody else has to build it. It runs on any PC from
# about 2015 on; without it the game uses the slow GDScript eyes.
cd "$(dirname "$0")" && gcc -O3 -march=x86-64-v3 -fno-math-errno -fno-trapping-math -fassociative-math -fno-signed-zeros -ffp-contract=fast -fPIC -shared \
	-fvisibility=hidden -Wall -s lidar_core.c -o liblidar_core.linux.x86_64.so -lm
