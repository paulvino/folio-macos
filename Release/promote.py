"""Atomic directory promotion on macOS. RENAME_EXCL forbids replacement or nesting."""
import ctypes, os, sys
lib = ctypes.CDLL(None, use_errno=True)
if lib.renamex_np(os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), 4):
    code = ctypes.get_errno()
    raise OSError(code, os.strerror(code))
