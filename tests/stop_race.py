"""Drive one Ctrl-Z/fg race, keeping the PTY open through job cleanup."""
import os
import pty
import re
import select
import signal
import time


def until(marker):
    deadline = time.monotonic() + 5
    out = b""
    while marker not in out:
        left = deadline - time.monotonic()
        if left <= 0 or not select.select([fd], [], [], left)[0]:
            raise TimeoutError(f"waiting for {marker!r} after {out!r}")
        chunk = os.read(fd, 4096)
        if not chunk:
            raise EOFError(out)
        out += chunk
    print(out.decode(errors="replace"), end="", flush=True)
    return out


shell, fd = pty.fork()
if not shell:
    os.execlp("zsh", "zsh", "-di")

groups = {shell}
try:
    until(b"READY> ")
    os.write(fd, b"upgrade\n")
    start = until(b":started")
    stub, wrapper = map(int, re.search(rb"(\d+) (\d+):started", start).groups())
    assert os.getpgid(stub) == wrapper == os.tcgetpgrp(fd) != shell
    groups.add(wrapper)
    # Give the waiting wrapper many chances to observe a stopped child
    # before the terminal stops the whole job.
    for _ in range(30):
        assert os.getsid(stub) == shell
        os.kill(stub, signal.SIGSTOP)
        time.sleep(.001)
    os.write(fd, b"\x1a")
    stopped = until(b"READY> ")
    # zsh puts the rest of the function in its own stopped process group.
    groups.update(map(int, re.findall(rb":(\d+)=", stopped)))
    os.write(fd, b"fg\n")
    until(b"READY> ")
finally:
    # Closing the PTY alone can orphan both the spinner and the continuation.
    for pid in groups:
        try:
            if os.getsid(pid) == shell and os.getpgid(pid) == pid:
                os.killpg(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    os.waitpid(shell, 0)
    os.close(fd)
