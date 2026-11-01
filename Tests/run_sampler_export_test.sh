#!/bin/zsh
# Real-file export test for the Octatrack SAMPLER tab (see sampler_export_test.swift). Needs the Octatrack Slicer repo
# (exporter sources + its otcheck validator). Writes only into a temporary folder.
set -euo pipefail
src=${0:A:h:h}
slicer=~/Music/"Music Production/Hardware/Octatrack Slicer"
core="$slicer/Sources/Core"
otcheck="$slicer/validator/target/release/otcheck"
library=~/Music/"Music Production/Samples/User Library/Samples"
work=/private/tmp/octa-sampler-test
mkdir -p "$work"
cp "$src/Tests/sampler_export_test.swift" "$work/main.swift"
xcrun swiftc -O "$work/main.swift" "$src/OctaSamplerModel.swift" "$src/OctaSamplerAudio.swift" "$src/OctaCardModel.swift" "$src/OctaCardStore.swift" \
  "$core/WAV.swift" "$core/Slices.swift" "$core/OTFile.swift" "$core/Resampler.swift" "$core/OctatrackExport.swift" "$core/Onsets.swift" \
  -framework AVFoundation -framework Accelerate -module-cache-path /private/tmp/deluge-swift-cache -o "$work/sampler-export-test"
# Mixed formats on purpose: 44.1k/24 stereo, 48k/16 mono, 44.1k/16 mono, AIFF, 96k/24 stereo, 48k float stereo, 4-bit ADPCM.
"$work/sampler-export-test" "$otcheck" "$work/out" \
  "$library/04 Multi/Multi_PERC_CRSP_TECHNOID.wav" \
  "$library/04 Multi/Multi_FX_Metal_PM01_LTHR.wav" \
  "$library/01 One-Shots/Wood Hits/WDHIT_DRK_SIDE_MID.wav" \
  "$library/01 One-Shots/Wavetables/WT_32_Bend-Square.aiff" \
  "$library/01 One-Shots/Wood Hits/WDHIT_ELK_Top_OS.wav" \
  "$library/01 One-Shots/Wood Hits/WDHIT_TABLA_HIT_LOW_SHRT.wav" \
  "$library/01 One-Shots/Wood Hits/WDHIT_RIM_CR_RIM_A#3.wav"
