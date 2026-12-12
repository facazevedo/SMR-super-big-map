"""Attach to a game and record first-chance exceptions (not breakpoints) with full integer context.

usage: catcher.py <pid> <seconds> <out.json>
Passes every exception on to the game (DBG_EXCEPTION_NOT_HANDLED); detaches at the end or at exit.
"""
import ctypes, ctypes.wintypes as W, json, sys, time
k32 = ctypes.WinDLL("kernel32", use_last_error=True)
pid, seconds, outp = int(sys.argv[1]), float(sys.argv[2]), sys.argv[3]
DBG_CONTINUE, DBG_EXCEPTION_NOT_HANDLED = 0x00010002, 0x80010001
class EXCEPTION_RECORD(ctypes.Structure):
    _fields_ = [("ExceptionCode", W.DWORD), ("ExceptionFlags", W.DWORD), ("ExceptionRecord", ctypes.c_void_p),
                ("ExceptionAddress", ctypes.c_void_p), ("NumberParameters", W.DWORD), ("pad", W.DWORD),
                ("ExceptionInformation", ctypes.c_uint64 * 15)]
class EXCEPTION_DEBUG_INFO(ctypes.Structure):
    _fields_ = [("ExceptionRecord", EXCEPTION_RECORD), ("dwFirstChance", W.DWORD)]
class DEBUG_EVENT(ctypes.Structure):
    _fields_ = [("dwDebugEventCode", W.DWORD), ("dwProcessId", W.DWORD), ("dwThreadId", W.DWORD), ("pad", W.DWORD),
                ("u", ctypes.c_byte * 160)]
k32.OpenProcess.restype = W.HANDLE; k32.OpenThread.restype = W.HANDLE
k32.GetThreadContext.argtypes = [W.HANDLE, ctypes.c_void_p]
k32.ContinueDebugEvent.argtypes = [W.DWORD, W.DWORD, W.DWORD]
k32.WaitForDebugEvent.argtypes = [ctypes.POINTER(DEBUG_EVENT), W.DWORD]
k32.ReadProcessMemory.argtypes = [W.HANDLE, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)]
proc = k32.OpenProcess(0x1F0FFF, False, pid)
REGS = ["rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi", "r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15", "rip"]
def ctx(tid):
    th = k32.OpenThread(0x1FFFFF, False, tid)
    buf = (ctypes.c_byte * (1232 + 16))(); addr = (ctypes.addressof(buf) + 15) & ~15
    ctypes.c_uint32.from_address(addr + 0x30).value = 0x10000B  # CONTROL|INTEGER|SEGMENTS
    ok = k32.GetThreadContext(th, ctypes.c_void_p(addr)); k32.CloseHandle(th)
    if not ok: return {}
    return {r: ctypes.c_uint64.from_address(addr + 0x78 + 8 * i).value for i, r in enumerate(REGS)}
def read(a, n):
    b = (ctypes.c_ubyte * n)(); got = ctypes.c_size_t()
    if not k32.ReadProcessMemory(proc, ctypes.c_void_p(a), b, n, ctypes.byref(got)): return b""
    return bytes(b[:got.value])
if not k32.DebugActiveProcess(pid): sys.exit("DebugActiveProcess failed %d" % ctypes.get_last_error())
k32.DebugSetProcessKillOnExit(False)
ev = DEBUG_EVENT(); records = []; module_base = 0; t_end = time.time() + seconds; exited = False
try:
    while time.time() < t_end:
        if not k32.WaitForDebugEvent(ctypes.byref(ev), 200): continue
        status = DBG_CONTINUE
        if ev.dwDebugEventCode == 1:
            info = EXCEPTION_DEBUG_INFO.from_buffer(ev.u); er = info.ExceptionRecord
            if er.ExceptionCode not in (0x80000003, 0x4000001F, 0x406D1388):
                status = DBG_EXCEPTION_NOT_HANDLED
                if len(records) < 40:
                    c = ctx(ev.dwThreadId)
                    rip = er.ExceptionAddress or 0
                    rec = {"code": hex(er.ExceptionCode), "first": info.dwFirstChance, "tid": ev.dwThreadId,
                           "rip": hex(rip), "rva": hex(rip - module_base) if module_base else None,
                           "info": [hex(er.ExceptionInformation[i]) for i in range(min(er.NumberParameters, 4))],
                           "regs": {k: hex(v) for k, v in c.items()},
                           "code_bytes": read(rip - 32, 64).hex(),
                           "stack": [hex(int.from_bytes(read(c.get("rsp", 0) + 8 * i, 8) or b"\0" * 8, "little")) for i in range(24)] if c else []}
                    records.append(rec)
                    print("exception", rec["code"], rec["rip"], rec["rva"], flush=True)
        elif ev.dwDebugEventCode == 3:
            module_base = ctypes.c_uint64.from_buffer(ev.u, 24).value
        elif ev.dwDebugEventCode == 5:
            exited = True
            k32.ContinueDebugEvent(ev.dwProcessId, ev.dwThreadId, DBG_CONTINUE); break
        k32.ContinueDebugEvent(ev.dwProcessId, ev.dwThreadId, status)
finally:
    if not exited: k32.DebugActiveProcessStop(pid)
    json.dump({"module_base": hex(module_base), "exited": exited, "records": records}, open(outp, "w"), indent=1)
    print("records", len(records), "exited", exited)
