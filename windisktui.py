# Write the Windows disk TUI utility to a file for the user to download.
# win_disk_tui.py
# Windows disks TUI: mount/unmount, prevent automount, hide/unhide in Explorer,
# assign/remove drive letters, BitLocker helpers. No external deps.
# Requires: Windows 10/11, Python 3.8+, PowerShell, admin rights for many actions.
import ctypes
import json
import os
import re
import signal
import subprocess
import sys
import time
from pathlib import Path

try:
    import winreg  # type: ignore
except Exception:
    winreg = None  # Non-Windows environments

APP_NAME = "WinDiskTUI"
STATE_PATH = Path(os.getenv("APPDATA", ".")) / APP_NAME
STATE_PATH.mkdir(parents=True, exist_ok=True)
STATE_FILE = STATE_PATH / "state.json"


def is_admin() -> bool:
    try:
        return bool(ctypes.windll.shell32.IsUserAnAdmin())
    except Exception:
        return False


def require_powershell() -> None:
    try:
        subprocess.run(["powershell.exe", "-NoProfile", "-Command", "$PSVersionTable.PSVersion"], 
                       capture_output=True, check=True)
    except Exception as e:
        print("PowerShell not available. Aborting.", e)
        sys.exit(2)


def run(cmd: list[str] | str, check: bool = False) -> subprocess.CompletedProcess:
    if isinstance(cmd, str):
        return subprocess.run(cmd, shell=True, capture_output=True, text=True, check=check)
    return subprocess.run(cmd, capture_output=True, text=True, check=check)


def ps_json(ps_cmd: str):
    """Run a PowerShell command and parse JSON output."""
    full = f"$ErrorActionPreference='Stop'; {ps_cmd} | ConvertTo-Json -Depth 5 -Compress"
    p = subprocess.run(["powershell.exe", "-NoProfile", "-Command", full],
                       capture_output=True, text=True)
    if p.returncode != 0:
        raise RuntimeError(p.stderr.strip() or "PowerShell error")
    out = p.stdout.strip()
    if not out:
        return []
    try:
        return json.loads(out)
    except json.JSONDecodeError:
        # Some PS objects serialize with BOM or extraneous messages; try cleanup.
        out = re.sub(r"(?s)^\ufeff", "", out)
        return json.loads(out)


def list_volumes() -> list[dict]:
    """Return a list of volume dicts with key fields."""
    cmd = (
        "Get-Volume | Select-Object DriveLetter,DriveType,FileSystem,FileSystemLabel,"
        "Path,Size,SizeRemaining,HealthStatus,BitLockerProtection"
    )
    data = ps_json(cmd)
    if isinstance(data, dict):
        data = [data]
    # Normalize None values
    for v in data:
        for k in ("DriveLetter", "DriveType", "FileSystem", "FileSystemLabel",
                  "Path", "Size", "SizeRemaining", "HealthStatus", "BitLockerProtection"):
            v[k] = v.get(k, None)
        # Make friendly types
        if v["DriveLetter"] is None:
            v["DriveLetter"] = ""
        else:
            v["DriveLetter"] = str(v["DriveLetter"]).strip()
        v["Path"] = (v["Path"] or "").strip()
        # Get Disk and Partition info for mapping if desired
    return data


def print_volumes(vols: list[dict]) -> None:
    if not vols:
        print("No volumes detected.")
        return
    header = f"{'Idx':>3}  {'Letter':<6} {'Label':<20} {'FS':<8} {'Type':<10} {'Health':<10} {'BitLocker':<10} {'Free/Size':<23} {'Path'}"
    print(header)
    print("-" * len(header))
    for i, v in enumerate(vols):
        letter = (v['DriveLetter'] + ":") if v['DriveLetter'] else "--"
        label = (v['FileSystemLabel'] or "")[:20]
        fs = v['FileSystem'] or ""
        dtype = str(v['DriveType'] or "")
        health = str(v['HealthStatus'] or "")
        bl = str(v.get('BitLockerProtection', ""))
        free = v['SizeRemaining'] or 0
        size = v['Size'] or 0
        def fmt_bytes(b):
            for unit in ["B","KB","MB","GB","TB","PB"]:
                if b < 1024 or unit == "PB":
                    return f"{b:.1f}{unit}"
                b /= 1024
        free_size = f"{fmt_bytes(free)}/{fmt_bytes(size)}" if size else "n/a"
        print(f"{i:>3}  {letter:<6} {label:<20} {fs:<8} {dtype:<10} {health:<10} {bl:<10} {free_size:<23} {v['Path']}")


def find_volume_by_index(vols: list[dict], idx: int) -> dict | None:
    if 0 <= idx < len(vols):
        return vols[idx]
    return None


def assign_letter(volume_path: str, letter: str) -> tuple[bool, str]:
    """Assign drive letter using mountvol."""
    letter = letter.upper().rstrip(":")
    target = f"{letter}:"
    if not re.fullmatch(r"[A-Z]", letter):
        return False, "Invalid letter."
    cmd = ["mountvol", target, volume_path]
    p = run(cmd)
    if p.returncode == 0:
        return True, f"Assigned {target} to {volume_path}"
    return False, p.stderr.strip() or p.stdout.strip()


def remove_letter(letter: str) -> tuple[bool, str]:
    """Remove drive letter (unmount)."""
    letter = letter.upper().rstrip(":")
    target = f"{letter}:"
    cmd = ["mountvol", target, "/D"]
    p = run(cmd)
    if p.returncode == 0:
        return True, f"Removed mount point {target}"
    return False, p.stderr.strip() or p.stdout.strip()


def set_automount(enable: bool) -> tuple[bool, str]:
    """Enable or disable automount via diskpart."""
    script = "automount enable" if enable else "automount disable"
    p = subprocess.run(["diskpart"], input=script, text=True, capture_output=True)
    ok = p.returncode == 0 and "DiskPart successfully" in p.stdout
    return ok, (p.stdout if ok else p.stderr or p.stdout)


def automount_scrub() -> tuple[bool, str]:
    p = subprocess.run(["diskpart"], input="automount scrub", text=True, capture_output=True)
    ok = p.returncode == 0 and "successfully scrubbed" in (p.stdout.lower())
    return ok, (p.stdout if ok else p.stderr or p.stdout)


def restart_explorer() -> None:
    subprocess.run(["taskkill", "/F", "/IM", "explorer.exe"], capture_output=True)
    time.sleep(0.7)
    subprocess.run(["explorer.exe"], capture_output=True)


def _get_explorer_masks():
    if winreg is None:
        raise RuntimeError("winreg not available")
    path = r"Software\Microsoft\Windows\CurrentVersion\Policies\Explorer"
    try:
        key = winreg.OpenKey(winreg.HKEY_CURRENT_USER, path, 0, winreg.KEY_READ)
    except FileNotFoundError:
        return 0, 0
    def get_dword(name):
        try:
            val, _ = winreg.QueryValueEx(key, name)
            return int(val)
        except FileNotFoundError:
            return 0
    no_drives = get_dword("NoDrives")
    no_view = get_dword("NoViewOnDrive")
    winreg.CloseKey(key)
    return no_drives, no_view


def _set_explorer_masks(no_drives: int, no_view: int):
    if winreg is None:
        raise RuntimeError("winreg not available")
    path = r"Software\Microsoft\Windows\CurrentVersion\Policies\Explorer"
    key = winreg.CreateKeyEx(winreg.HKEY_CURRENT_USER, path, 0, winreg.KEY_WRITE)
    winreg.SetValueEx(key, "NoDrives", 0, winreg.REG_DWORD, int(no_drives))
    winreg.SetValueEx(key, "NoViewOnDrive", 0, winreg.REG_DWORD, int(no_view))
    winreg.CloseKey(key)


def letters_to_mask(letters: list[str]) -> int:
    mask = 0
    for l in letters:
        if not l:
            continue
        c = l.upper().rstrip(":")
        if re.fullmatch(r"[A-Z]", c):
            bit = ord(c) - ord('A')
            mask |= (1 << bit)
    return mask


def hide_letters(letters: list[str]) -> tuple[bool, str]:
    """Hide from Explorer by setting user policy masks. Does not unmount."""
    cur_no_drives, cur_no_view = _get_explorer_masks()
    add_mask = letters_to_mask(letters)
    new_no_drives = cur_no_drives | add_mask
    new_no_view = cur_no_view | add_mask
    _set_explorer_masks(new_no_drives, new_no_view)
    state = load_state()
    hidden = set(state.get("hidden_letters", []))
    for l in letters:
        hidden.add(l.upper().rstrip(":"))
    state["hidden_letters"] = sorted(hidden)
    save_state(state)
    return True, f"Hid letters {', '.join(letters)} in Explorer for current user. Restart Explorer to apply."


def unhide_letters(letters: list[str] | None) -> tuple[bool, str]:
    """Unhide specific or all letters recorded in state."""
    cur_no_drives, cur_no_view = _get_explorer_masks()
    state = load_state()
    if letters is None or len(letters) == 0:
        letters = state.get("hidden_letters", [])
    remove_mask = letters_to_mask(letters)
    new_no_drives = cur_no_drives & (~remove_mask)
    new_no_view = cur_no_view & (~remove_mask)
    _set_explorer_masks(new_no_drives, new_no_view)
    # update state
    remain = sorted(set(state.get("hidden_letters", [])) - set([l.upper().rstrip(":") for l in letters]))
    state["hidden_letters"] = remain
    save_state(state)
    return True, f"Unhid letters {', '.join(letters)} in Explorer for current user. Restart Explorer to apply."


def bitlocker_status(target: str) -> tuple[bool, str]:
    """Return BitLocker status string for a letter or volume path."""
    # manage-bde accepts either drive letter or volume GUID path
    p = run(["manage-bde", "-status", target])
    if p.returncode != 0:
        return False, p.stderr.strip() or p.stdout.strip()
    return True, p.stdout


def bitlocker_lock(letter: str) -> tuple[bool, str]:
    p = run(["manage-bde", "-lock", f"{letter.rstrip(':')}:","-Force"])
    if p.returncode != 0:
        return False, p.stderr.strip() or p.stdout.strip()
    return True, p.stdout


def bitlocker_unlock(letter: str, password: str) -> tuple[bool, str]:
    p = subprocess.run(["manage-bde", "-unlock", f"{letter.rstrip(':')}:","-Password"], 
                       input=password+"\n", text=True, capture_output=True)
    if p.returncode != 0:
        return False, p.stderr.strip() or p.stdout.strip()
    return True, p.stdout


def bitlocker_enable_password(letter: str, password: str) -> tuple[bool, str]:
    # Adds a password protector and turns on encryption. This may take time.
    # Warning: Users should securely store recovery key.
    # Add password protector
    p1 = subprocess.run(["manage-bde", "-protectors", "-add", f"{letter.rstrip(':')}:","-Password"], 
                        input=password+"\n", text=True, capture_output=True)
    if p1.returncode != 0:
        return False, p1.stderr.strip() or p1.stdout.strip()
    # Turn on encryption
    p2 = run(["manage-bde", "-on", f"{letter.rstrip(':')}:"])
    if p2.returncode != 0:
        return False, p2.stderr.strip() or p2.stdout.strip()
    return True, p2.stdout


def load_state() -> dict:
    if STATE_FILE.exists():
        try:
            with open(STATE_FILE, "r", encoding="utf-8") as f:
                return json.load(f)
        except Exception:
            return {}
    return {}


def save_state(state: dict):
    with open(STATE_FILE, "w", encoding="utf-8") as f:
        json.dump(state, f, indent=2)


def prompt(msg: str) -> str:
    try:
        return input(msg).strip()
    except EOFError:
        return ""


def press_enter():
    input("\nPress Enter to continue...")


def main_menu():
    require_powershell()
    if not is_admin():
        print("Warning: Not running as Administrator. Some actions will fail.")
    while True:
        os.system("cls")
        print(f"{APP_NAME} — Windows Disk Manager (TUI)")
        print("=" * 50)
        print("1) List volumes")
        print("2) Assign drive letter to a volume")
        print("3) Remove drive letter (unmount)")
        print("4) Disable automount for new volumes")
        print("5) Enable automount for new volumes")
        print("6) Scrub all stale mount points")
        print("7) Hide drive letters in Explorer")
        print("8) Unhide drive letters in Explorer")
        print("9) BitLocker status")
        print("10) BitLocker lock a drive")
        print("11) BitLocker unlock a drive")
        print("12) Enable BitLocker with a password protector")
        print("13) Restart Explorer to apply hide/show")
        print("0) Exit")
        choice = prompt("\nSelect: ")
        if choice == "1":
            try:
                vols = list_volumes()
                print_volumes(vols)
            except Exception as e:
                print("Error:", e)
            press_enter()
        elif choice == "2":
            try:
                vols = list_volumes()
                print_volumes(vols)
                idx = prompt("Enter volume index to assign: ")
                if not idx.isdigit():
                    print("Invalid index.")
                    press_enter(); continue
                v = find_volume_by_index(vols, int(idx))
                if not v:
                    print("Index out of range."); press_enter(); continue
                letter = prompt("Enter drive letter to assign (e.g., X): ")
                ok, msg = assign_letter(v["Path"], letter)
                print(msg)
            except Exception as e:
                print("Error:", e)
            press_enter()
        elif choice == "3":
            letter = prompt("Enter drive letter to remove (e.g., X): ")
            ok, msg = remove_letter(letter)
            print(msg)
            press_enter()
        elif choice == "4":
            ok, msg = set_automount(False)
            print(msg)
            press_enter()
        elif choice == "5":
            ok, msg = set_automount(True)
            print(msg)
            press_enter()
        elif choice == "6":
            ok, msg = automount_scrub()
            print(msg)
            press_enter()
        elif choice == "7":
            letters = prompt("Letters to hide (comma separated, e.g., D,E,F): ")
            arr = [s.strip().upper().rstrip(":") for s in letters.split(",") if s.strip()]
            try:
                ok, msg = hide_letters(arr)
                print(msg)
            except Exception as e:
                print("Error:", e)
            press_enter()
        elif choice == "8":
            letters = prompt("Letters to unhide (comma separated) or empty to unhide recorded set: ")
            arr = [s.strip().upper().rstrip(":") for s in letters.split(",") if s.strip()] if letters else None
            try:
                ok, msg = unhide_letters(arr)
                print(msg)
            except Exception as e:
                print("Error:", e)
            press_enter()
        elif choice == "9":
            tgt = prompt("Enter drive letter or volume path (e.g., E: or \\\\?\\Volume{GUID}\\): ")
            ok, msg = bitlocker_status(tgt)
            print(msg)
            press_enter()
        elif choice == "10":
            letter = prompt("Enter drive letter to lock (BitLocker): ")
            ok, msg = bitlocker_lock(letter)
            print(msg)
            press_enter()
        elif choice == "11":
            letter = prompt("Enter drive letter to unlock (BitLocker): ")
            password = prompt("Enter password (input visible): ")
            ok, msg = bitlocker_unlock(letter, password)
            print(msg)
            press_enter()
        elif choice == "12":
            letter = prompt("Enter drive letter to enable BitLocker on: ")
            print("Warning: Enabling BitLocker may take time. Store your recovery key securely.")
            password = prompt("Enter password protector (input visible): ")
            ok, msg = bitlocker_enable_password(letter, password)
            print(msg)
            press_enter()
        elif choice == "13":
            restart_explorer()
            print("Explorer restarted.")
            press_enter()
        elif choice == "0":
            print("Bye.")
            return
        else:
            print("Invalid selection.")
            time.sleep(1)


if __name__ == "__main__":
    if os.name != "nt":
        print("This tool is for Windows.")
        sys.exit(1)
    try:
        main_menu()
    except KeyboardInterrupt:
        print("\nInterrupted.")

with open('/mnt/data/win_disk_tui.py', 'w', encoding='utf-8') as f:
    f.write(code)


