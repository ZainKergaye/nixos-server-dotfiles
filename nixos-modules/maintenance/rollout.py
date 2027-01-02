import os
import subprocess
import sys
import time
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from urllib.request import Request, urlopen


@dataclass(frozen=True)
class WorkerStatus:
    boot_id: str
    booted_profile: str
    comin_profile: str
    reboot_needed: bool
    active_services: frozenset[str]


def run_remote(address, command, identity, known_hosts, source):
    return subprocess.run(
        [
            "ssh", "-F", "/dev/null", "-b", source, "-i", identity,
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=5",
            "-o", "IdentitiesOnly=yes",
            "-o", "IdentityAgent=none",
            "-o", "StrictHostKeyChecking=yes",
            "-o", f"UserKnownHostsFile={known_hosts}",
            "-o", "GlobalKnownHostsFile=/dev/null",
            f"worker-maintenance@{address}", command,
        ],
        check=True,
        capture_output=True,
        text=True,
        timeout=15,
    ).stdout.strip()


def worker_status(remote, address):
    boot_id, booted, profile, reboot, *services = remote(address, "status").splitlines()
    if reboot not in {"comin_need_to_reboot 0", "comin_need_to_reboot 1"}:
        raise ValueError(f"{address} returned an invalid reboot flag")
    return WorkerStatus(boot_id, booted, profile, reboot.endswith(" 1"), frozenset(services))


def wait_for_recovery(remote, address, before):
    deadline = time.monotonic() + 8 * 60
    while time.monotonic() < deadline:
        time.sleep(15)
        try:
            after = worker_status(remote, address)
        except (subprocess.SubprocessError, ValueError):
            continue
        if (
            after.boot_id != before.boot_id
            and after.booted_profile == before.comin_profile
            and not after.reboot_needed
            and before.active_services <= after.active_services
        ):
            return
    raise RuntimeError(f"{address} did not boot the expected profile and restore its services")


def notify(title, message):
    request = Request(
        "http://127.0.0.1:2586/router-alerts",
        data=message.encode(),
        headers={"Title": title},
    )
    with urlopen(request, timeout=10):
        pass


def rollout(remote, state_directory, addresses):
    pending = state_directory / "pending-worker"
    if pending.exists():
        address = pending.read_text().strip()
        raise RuntimeError(f"previous maintenance of {address} still needs verification")

    candidates = []
    for address in addresses:
        try:
            status = worker_status(remote, address)
        except (subprocess.SubprocessError, ValueError) as error:
            print(f"{address}: unable to check status, skipping ({error})")
            continue
        if status.reboot_needed:
            candidates.append(address)

    if not candidates:
        print("No reachable workers report a pending reboot")
        return

    notify(
        "Worker maintenance starts in five minutes",
        "Pending Comin reboots: " + ", ".join(candidates),
    )
    time.sleep(5 * 60)

    for address in candidates:
        before = worker_status(remote, address)
        if not before.reboot_needed:
            print(f"{address}: reboot is no longer pending")
            continue
        with pending.open("x") as file:
            file.write(address + "\n")
            file.flush()
            os.fsync(file.fileno())
        directory = os.open(state_directory, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
        result = remote(address, "reboot")
        if result.startswith("skip: "):
            print(f"{address}: {result}")
            pending.unlink()
            continue
        if result != "scheduled":
            raise RuntimeError(f"{address} did not confirm scheduling its reboot")
        print(f"{address}: reboot scheduled, waiting for recovery")
        wait_for_recovery(remote, address, before)
        print(f"{address}: reboot and service recovery verified")
        pending.unlink()


def main():
    identity, known_hosts, source, state_directory, *addresses = sys.argv[1:]
    now = datetime.now().astimezone()
    if now.weekday() != 6 or now.hour != 5:
        print("Outside the Sunday 05:00–06:00 Mountain maintenance window")
        return 0

    def remote(address, command):
        return run_remote(address, command, identity, known_hosts, source)

    try:
        rollout(remote, Path(state_directory), addresses)
    except (OSError, RuntimeError, subprocess.SubprocessError, ValueError) as error:
        print(f"Worker maintenance stopped: {error}", file=sys.stderr)
        try:
            notify("Worker maintenance stopped", str(error))
        except OSError as notification_error:
            print(f"Could not send maintenance alert: {notification_error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
