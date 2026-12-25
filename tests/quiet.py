"""Run a live check on a private Windows desktop, so it never shows a window or takes focus.

python tests/quiet.py out/tour.log uv run tests/live_tour.py
Output goes to the log file. The exit code is the command's own.
"""
import ctypes
from ctypes import wintypes as w
import msvcrt
import subprocess
import sys

DESKTOP = "jionghun_checks"
BELOW_NORMAL, NO_WINDOW, USE_HANDLES, GENERIC_ALL = 0x4000, 0x08000000, 0x100, 0x10000000


class StartupInfo(ctypes.Structure):
    _fields_ = [("cb", w.DWORD), ("reserved", w.LPWSTR), ("desktop", w.LPWSTR), ("title", w.LPWSTR),
                *((name, w.DWORD) for name in ("x", "y", "width", "height", "columns", "rows", "fill", "flags")),
                ("show", w.WORD), ("reserved_size", w.WORD), ("reserved_data", ctypes.c_void_p),
                ("stdin", w.HANDLE), ("stdout", w.HANDLE), ("stderr", w.HANDLE)]


class ProcessInfo(ctypes.Structure):
    _fields_ = [("process", w.HANDLE), ("thread", w.HANDLE), ("pid", w.DWORD), ("tid", w.DWORD)]


def main(log, *command):
    user = ctypes.WinDLL("user32", use_last_error=True)
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    user.CreateDesktopW.restype = w.HANDLE
    user.CreateDesktopW.argtypes = [w.LPCWSTR, w.LPCWSTR, ctypes.c_void_p, w.DWORD, w.DWORD, ctypes.c_void_p]
    desktop = user.CreateDesktopW(DESKTOP, None, None, 0, GENERIC_ALL, None)
    if not desktop:
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        with open(log, "wb") as output:
            handle = msvcrt.get_osfhandle(output.fileno())
            kernel.SetHandleInformation(w.HANDLE(handle), 1, 1)
            info, child = StartupInfo(), ProcessInfo()
            info.cb = ctypes.sizeof(info)
            # Child processes inherit the desktop, so mkxp-z and Godot land there too.
            info.desktop = "winsta0\\" + DESKTOP
            info.flags, info.stdout, info.stderr = USE_HANDLES, handle, handle
            line = ctypes.create_unicode_buffer(subprocess.list2cmdline(command))
            if not kernel.CreateProcessW(None, line, None, None, True, BELOW_NORMAL | NO_WINDOW, None, None,
                                         ctypes.byref(info), ctypes.byref(child)):
                raise ctypes.WinError(ctypes.get_last_error())
            kernel.WaitForSingleObject(child.process, 0xFFFFFFFF)
            code = w.DWORD()
            kernel.GetExitCodeProcess(child.process, ctypes.byref(code))
            kernel.CloseHandle(child.thread)
            kernel.CloseHandle(child.process)
            return code.value
    finally:
        user.CloseDesktop(w.HANDLE(desktop))


if __name__ == "__main__":
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    raise SystemExit(main(*sys.argv[1:]))
