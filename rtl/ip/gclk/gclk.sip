set_global_assignment -entity "gclk" -library "lib_gclk" -name IP_TOOL_NAME "altera_pll"
set_global_assignment -entity "gclk" -library "lib_gclk" -name IP_TOOL_VERSION "20.1"
set_global_assignment -entity "gclk" -library "lib_gclk" -name IP_TOOL_ENV "mwpim"
set_global_assignment -library "lib_gclk" -name SPD_FILE [file join $::quartus(sip_path) "gclk.spd"]

set_global_assignment -library "lib_gclk" -name MISC_FILE [file join $::quartus(sip_path) "gclk_sim/gclk.vo"]
