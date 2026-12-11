"""Copy a chunk, then acknowledge receipt before the remote command exits."""

import select
import subprocess
import sys

TIMEOUT = 30


def download(path, expected, command):
    with open(path, "wb") as chunk, subprocess.Popen(
        command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0
    ) as proc:
        try:
            received = 0
            while received < expected:
                if not select.select([proc.stdout], [], [], TIMEOUT)[0]:
                    raise TimeoutError(f"No chunk data for {TIMEOUT}s ({received}/{expected} bytes)")
                block = proc.stdout.read(min(1024 * 1024, expected - received))
                if not block:
                    raise OSError(f"Incomplete archive chunk: {received}/{expected} bytes")
                chunk.write(block)
                received += len(block)

            # exec can drop buffered stdout if the remote command exits first.
            chunk.flush()
            proc.stdin.write(b"received\n")
            if not select.select([proc.stdout], [], [], TIMEOUT)[0]:
                raise TimeoutError("Exec stream stayed open after acknowledgment")
            if proc.stdout.read(1):
                raise OSError(f"Archive chunk exceeded the expected {expected} bytes")
            status = proc.wait(timeout=TIMEOUT)
            if status:
                raise OSError(f"kubectl exec exited with status {status}")
        finally:
            if proc.poll() is None:
                proc.kill()


if __name__ == "__main__":
    try:
        download(sys.argv[1], int(sys.argv[2]), sys.argv[3:])
    except (OSError, subprocess.TimeoutExpired) as exc:
        sys.exit(str(exc))
