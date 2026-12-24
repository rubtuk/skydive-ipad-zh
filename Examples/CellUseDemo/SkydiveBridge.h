// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
#import "SkydiveAudio.h"
#include <stdbool.h>
#include <stdint.h>

// Fixed app choices only, served by the current paired screenshot loop.
uint64_t skydive_launch_begin(uint32_t target);
int32_t skydive_launch_poll(uint64_t request, bool clear);
bool skydive_launch_available(void);
int32_t skydive_launch_ms(uint64_t request, bool service);
uint64_t skydive_frame_sample(void);
bool skydive_keyboard_registered(void);
uint64_t skydive_dvt_evidence(void);
uint64_t skydive_dvt_request_stats(void);
uint64_t skydive_dvt_gaps(void);
uint64_t skydive_tunnel_receive_stats(void);
uint64_t skydive_dvt_fragment_stats(void);
void skydive_reset_sample(void);
