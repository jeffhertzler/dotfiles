"""Restore Steam's saved idle timeout on the first wireless slot of one Windows puck."""

import argparse
import ctypes
import logging
from logging.handlers import RotatingFileHandler
import os
from pathlib import Path
import re
import time


# Valve feature protocol, ID_GET/SET_SETTINGS_VALUES and SETTING_SLEEP_INACTIVITY_TIMEOUT
# https://github.com/libsdl-org/SDL/blob/main/src/joystick/hidapi/steam/controller_constants.h
GET_TIMEOUT = bytes([1, 0x89, 3, 50])
SET_TIMEOUT = bytes([1, 0x87, 3, 50])
MINUTES = (5, 10, 15, 30, 60, 120)
NEVER = 9999  # Steam UI value, not a 16-bit duration in seconds
DEFAULT = 15 * 60
EVENT = re.compile(rb"Lizard Mode: (?:Reverting to default M/KB Configuration|Restoring app mapping)"
                   rb"|Controller \d+ connected, configuring it now")
PREFERENCE = re.compile(rb'^\s*"CSettingsPanelGameController\.Timeout"\s+"(\d+)"\s*$', re.M)


def read_timeout(device):
    device.send_feature_report(GET_TIMEOUT.ljust(65, b"\0"))
    # A puck can take several USB reads to return the wireless reply.
    for _ in range(12):
        time.sleep(0.02)
        try:
            reply = bytes(device.get_feature_report(1, 65))
        except OSError:
            continue
        if len(reply) >= 6 and reply[:4] == GET_TIMEOUT:
            return int.from_bytes(reply[4:6], "little")
    return None


def saved_minutes(data):
    matches = PREFERENCE.findall(data)
    if len(matches) == 1 and len(matches[0]) <= 4:
        value = int(matches[0])
        if value in (*MINUTES, NEVER):
            return value
    return None


class Preference:
    """Only reuse a confirmed device value for the same account and preference."""

    def __init__(self):
        self.identity = self.confirmed = None

    def select(self, user, minutes):
        if self.identity != (user, minutes):
            self.identity = (user, minutes)
            self.confirmed = None

    def target(self, current):
        minutes = self.identity[1]
        if minutes in MINUTES:
            return minutes * 60
        # Never has no documented conversion. Learn it from Steam on this
        # connection, excluding any stale value from the normal duration menu.
        if minutes == NEVER:
            if current is not None and current not in {m * 60 for m in MINUTES}:
                self.confirmed = current
            return self.confirmed
        return None


def restore(device, preference):
    before = read_timeout(device)
    target = preference.target(before)
    after = before
    if before == DEFAULT and target not in (None, DEFAULT):
        command = (SET_TIMEOUT + target.to_bytes(2, "little")).ljust(65, b"\0")
        if device.send_feature_report(command) != len(command):
            raise OSError("Incomplete timeout write")
        time.sleep(0.35)
        after = read_timeout(device)
        if after != target:
            logging.warning("Could not verify restoration")
    if after == target and target is not None:
        preference.confirmed = after
    return before, after


def puck_path(devices, serial):
    paths = [d["path"] for d in devices if d["serial_number"] == serial
             and d["product_string"] == "Steam Controller Puck"
             and d["interface_number"] == 2 and d["usage_page"] == 0xFF00 and d["usage"] == 1]
    return paths[0] if len(paths) == 1 else None


def check(steam, serial, preference):
    import hid
    import winreg

    with winreg.OpenKey(winreg.HKEY_CURRENT_USER, r"Software\Valve\Steam\ActiveProcess") as key:
        user = winreg.QueryValueEx(key, "ActiveUser")[0]
        if not user or not winreg.QueryValueEx(key, "pid")[0]:
            return
    config = steam / "userdata" / str(user) / "config" / "localconfig.vdf"
    minutes = saved_minutes(config.read_bytes())
    preference.select(user, minutes)
    if minutes is None:
        logging.info("No unambiguous saved preference, skipping")
        return
    path = puck_path(hid.enumerate(0x28DE, 0x1304), serial)
    if not path:
        return
    device = hid.device()
    device.open_path(path)
    try:
        before, after = restore(device, preference)
        logging.info("Steam preference %s, device timer %s -> %s, confirmed %s",
                     "Never" if minutes == NEVER else f"{minutes} min",
                     before, after, preference.confirmed)
    finally:
        device.close()


def changes(path, cursor):
    # Follow only new events. Steam replaces this log when it rotates.
    stat = path.stat()
    current = (stat.st_ino, stat.st_size)
    if cursor is None or cursor[0] != current[0] or cursor[1] > current[1]:
        return current, True
    if cursor == current:
        return current, False
    with path.open("rb") as stream:
        start = max(cursor[1], current[1] - 65536)
        stream.seek(start)
        data = stream.read(current[1] - start)
        # Leave a partial final line for the next pass.
        data = data[:data.rfind(b"\n") + 1]
        return (current[0], start + len(data)), bool(EVENT.search(data))


def watch(steam, serial):
    cursor = due = None
    preference = Preference()
    while True:
        try:
            cursor, event = changes(steam / "logs" / "controller_ui.txt", cursor)
        except FileNotFoundError:
            cursor = due = None
            time.sleep(5)
            continue
        except OSError as error:
            logging.warning("%s", error)
            time.sleep(5)
            continue
        if event:
            due = time.monotonic() + 1
        if due is not None and time.monotonic() >= due:
            due = None
            try:
                check(steam, serial, preference)
            except OSError as error:
                logging.warning("%s", error)
        time.sleep(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--puck", required=True)
    parser.add_argument("--steam", type=Path, required=True)
    args = parser.parse_args()
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.CreateMutexW.restype = ctypes.c_void_p
    mutex = kernel.CreateMutexW(None, False, r"Local\SteamControllerTimeout")
    if not mutex:
        raise ctypes.WinError(ctypes.get_last_error())
    if ctypes.get_last_error() == 183:  # ERROR_ALREADY_EXISTS
        return
    folder = Path(os.environ["LOCALAPPDATA"]) / "SteamControllerTimeout"
    folder.mkdir(exist_ok=True)
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s",
                        handlers=[RotatingFileHandler(folder / "watch.log", maxBytes=128000, backupCount=1)])
    logging.info("Watching Steam controller mode changes, PID %s", os.getpid())
    watch(args.steam, args.puck)


if __name__ == "__main__":
    main()
