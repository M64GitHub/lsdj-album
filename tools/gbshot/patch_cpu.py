# Copy Gambatte's cpu.cpp with profiling hooks for gbprof: cycles per PC, a ring
# of recent PCs that freezes at the first instruction below $0040, and the cycle
# count of every timer ISR entry ($0050, the music tick).
# usage: patch_cpu.py path/to/cpu.cpp out.cpp
# SPDX-License-Identifier: GPL-2.0-or-later
import sys
s = open(sys.argv[1]).read()
def rep(old, new):
    global s
    if s.count(old) != 1:
        sys.exit(f"patch_cpu: Gambatte's cpu.cpp changed, can't find: {old.strip()[:50]}")
    s = s.replace(old, new)
rep("void CPU::process(unsigned long const cycles) {",
    "unsigned long long g_prof[65536]; bool g_prof_on; unsigned short g_ring[4096]; unsigned g_ring_i;\n"
    "unsigned long g_ticks[1 << 20]; unsigned g_nticks;\n"
    "static unsigned short g_prof_pc; static unsigned long g_prof_cc; static bool g_frozen;\n"
    "void CPU::process(unsigned long const cycles) {")
rep("""			unsigned char opcode;

			PC_READ(opcode);""","""			unsigned char opcode;
			if (g_prof_on) g_prof[g_prof_pc] += cycleCounter - g_prof_cc;
			g_prof_pc = pc; g_prof_cc = cycleCounter;
			if (!g_frozen) { g_ring[g_ring_i++ & 4095] = pc; if (pc < 0x40) g_frozen = true; }
			if (pc == 0x50 && g_nticks < (1u << 20)) g_ticks[g_nticks++] = cycleCounter;

			PC_READ(opcode);""")
rep("""		if (mem_.halted()) {
			if (cycleCounter < mem_.nextEventTime()) {""","""		if (mem_.halted()) {
			if (g_prof_on) g_prof[g_prof_pc] += cycleCounter - g_prof_cc;
			g_prof_cc = cycleCounter;
			if (cycleCounter < mem_.nextEventTime()) {""")
open(sys.argv[2], "w").write(s)
