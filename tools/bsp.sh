#!/bin/bash
cd $(dirname $0)
./gen_headers.pl pmb887x ../../bsp/lib/gen
./gen_dsp_headers.pl pmb887x ../../bsp/lib/gen
