# Generate bitstream from the area-optimized routed design.
open_checkpoint build_720p_opt/routed.dcp
write_bitstream -force build_720p_opt/snooker_720p_opt.bit
puts "BITSTREAM_RESULT: build_720p_opt/snooker_720p_opt.bit"
