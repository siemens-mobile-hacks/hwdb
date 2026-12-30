#!/bin/bash
cd $(dirname $0)
./gen_headers.pl pmb887x ../../bsp/lib/gen
./gen_dsp_headers.pl pmb887x ../../bsp/lib/gen
./gen_headers.pl omap ../../omap-bsp/include/gen
./gen_headers.pl c166 ../../egold-bsp/lib/gen
./gen_dsp_headers.pl c166 ../../egold-bsp/lib/gen
./gen_headers.pl msm ../../msm-bsp/include/gen
