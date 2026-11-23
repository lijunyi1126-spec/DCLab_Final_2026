# Generate a separate candidate bitstream from the timing-clean routed design.
open_checkpoint build_720p/routed.dcp
write_bitstream -force build_720p/snooker_720p.bit
puts "BITSTREAM_RESULT: build_720p/snooker_720p.bit"
