#!/usr/bin/env python3
# -*- coding: utf-8 -*-
#
# Solvionyx OS — Calamares Python module: create-user
#
# PURPOSE: Creates user by directly editing /etc/passwd, /etc/shadow,
#   /etc/group, /etc/gshadow — NO useradd, NO chpasswd, NO chroot syscall.
#   This is the only approach that works when chroot() is blocked inside
#   a live VM environment.
#

import os
import shutil
import subprocess
import libcalamares


def pretty_name():
    return "Creating user account"


# ─── Helpers ──────────────────────────────────────────────────────────────────

def _deobscure(text):
    """Reverse Calamares' String::obscure().

    The users module stores the password as
        gs->insert("password", Calamares::String::obscure(userPassword()))
    so globalstorage never holds plaintext. obscure() maps each character
    with codepoint > 0x21 to (0x1001F - codepoint) and leaves anything <= 0x21
    alone, which makes it an involution -- applying it again restores the
    original.
    """
    out = []
    for ch in text:
        cp = ord(ch)
        out.append(ch if cp <= 0x21 else chr(0x1001F - cp))
    return "".join(out)


def _read_password(gs):
    """Get the plaintext password out of globalstorage.

    The key is "password", NOT "userPassword" -- reading the wrong key
    returned nothing, so this module wrote "!" into /etc/shadow and every
    installed system had a locked account that rejected the password set
    during installation.
    """
    raw = gs.value("password")
    if raw:
        return _deobscure(raw)
    # Older/alternative key, stored in the clear.
    return gs.value("userPassword") or ""


def _hash_password(password):
    """Hash password with SHA-512 using openssl (runs on live host, no chroot)."""
    r = subprocess.run(
        ["openssl", "passwd", "-6", "-stdin"],
        input=password, capture_output=True, text=True
    )
    if r.returncode == 0 and r.stdout.strip():
        return r.stdout.strip()
    # Fallback: Python crypt module
    try:
        import crypt
        return crypt.crypt(password, crypt.mksalt(crypt.METHOD_SHA512))
    except Exception:
        pass
    return "!"  # locked — better than crashing


def _next_uid(passwd_file):
    """Find the next free UID >= 1000."""
    used = set()
    try:
        with open(passwd_file) as f:
            for line in f:
                parts = line.strip().split(":")
                if len(parts) >= 3:
                    try:
                        used.add(int(parts[2]))
                    except ValueError:
                        pass
    except OSError:
        pass
    uid = 1000
    while uid in used:
        uid += 1
    return uid


def _append_line(filepath, line):
    with open(filepath, "a") as f:
        f.write(line.rstrip("\n") + "\n")


def _group_exists(group_file, groupname):
    try:
        with open(group_file) as f:
            for line in f:
                if line.startswith(groupname + ":"):
                    return True
    except OSError:
        pass
    return False


def _ensure_group(group_file, gshadow_file, groupname, gid):
    if not _group_exists(group_file, groupname):
        _append_line(group_file, f"{groupname}:x:{gid}:")
        if os.path.exists(gshadow_file):
            _append_line(gshadow_file, f"{groupname}:!::")


def _add_user_to_group(group_file, groupname, username):
    try:
        with open(group_file) as f:
            lines = f.readlines()
    except OSError:
        return
    new_lines = []
    for line in lines:
        parts = line.rstrip("\n").split(":")
        if len(parts) == 4 and parts[0] == groupname:
            members = [m for m in parts[3].split(",") if m]
            if username not in members:
                members.append(username)
            parts[3] = ",".join(members)
            line = ":".join(parts) + "\n"
        new_lines.append(line)
    with open(group_file, "w") as f:
        f.writelines(new_lines)


# ─── Main ─────────────────────────────────────────────────────────────────────

def run():
    """Create user by directly editing /etc/passwd, /etc/shadow, /etc/group.
    No useradd, no chpasswd, no chroot() syscall — works in all environments."""
    gs = libcalamares.globalstorage

    root      = gs.value("rootMountPoint")
    username  = (gs.value("username") or gs.value("loginName") or "").strip()
    password  = _read_password(gs)
    full_name = (gs.value("fullname") or username or "Solvionyx User").strip()

    if not root:
        return ("No root mount point",
                "rootMountPoint is not set in global storage.")
    if not username:
        return ("No username provided",
                "loginName / username not found in global storage.")

    libcalamares.utils.debug(f"[create-user] user={username!r}  root={root!r}")

    passwd_file  = os.path.join(root, "etc/passwd")
    shadow_file  = os.path.join(root, "etc/shadow")
    group_file   = os.path.join(root, "etc/group")
    gshadow_file = os.path.join(root, "etc/gshadow")

    # ── 1. Ensure shadow files exist ─────────────────────────────────────────
    for fpath in (shadow_file, gshadow_file):
        if not os.path.exists(fpath):
            open(fpath, "a").close()
            os.chmod(fpath, 0o640)

    # ── 2. Skip if user already exists ───────────────────────────────────────
    try:
        with open(passwd_file) as f:
            for line in f:
                if line.startswith(username + ":"):
                    libcalamares.utils.debug(f"[create-user] {username!r} already exists, skipping")
                    return None
    except OSError:
        pass

    # ── 3. Choose UID / GID ───────────────────────────────────────────────────
    uid = _next_uid(passwd_file)
    gid = uid
    libcalamares.utils.debug(f"[create-user] uid={uid} gid={gid}")

    # ── 4. Create primary group ───────────────────────────────────────────────
    _ensure_group(group_file, gshadow_file, username, gid)

    # ── 5. Write /etc/passwd entry ────────────────────────────────────────────
    _append_line(passwd_file,
        f"{username}:x:{uid}:{gid}:{full_name}:/home/{username}:/bin/bash")

    # ── 6. Write /etc/shadow entry ────────────────────────────────────────────
    if not password:
        return ("No password for the new account",
                "Calamares did not provide a password for {!r}. Refusing to write a "
                "locked account -- that produces a system nobody can log in to."
                .format(username))
    pw_hash = _hash_password(password)
    if not pw_hash or not pw_hash.startswith("$"):
        return ("Could not hash the password",
                "Password hashing produced {!r}, which is not a valid crypt hash."
                .format(pw_hash))
    _append_line(shadow_file, f"{username}:{pw_hash}:19000:0:99999:7:::")

    # ── 7. Create home dir from /etc/skel ─────────────────────────────────────
    home_path = os.path.join(root, "home", username)
    skel_path = os.path.join(root, "etc/skel")
    os.makedirs(home_path, exist_ok=True)
    if os.path.isdir(skel_path):
        for item in os.listdir(skel_path):
            s = os.path.join(skel_path, item)
            d = os.path.join(home_path, item)
            try:
                if os.path.isdir(s):
                    shutil.copytree(s, d, dirs_exist_ok=True)
                else:
                    shutil.copy2(s, d)
            except Exception:
                pass

    # ── 8. Set ownership ──────────────────────────────────────────────────────
    try:
        os.chown(home_path, uid, gid)
        for dirpath, dirnames, filenames in os.walk(home_path):
            os.chown(dirpath, uid, gid)
            for fname in filenames:
                try:
                    os.chown(os.path.join(dirpath, fname), uid, gid)
                except Exception:
                    pass
    except Exception as e:
        libcalamares.utils.debug(f"[create-user] chown warning: {e}")

    # ── 9. Add user to standard system groups ─────────────────────────────────
    standard_groups = [
        ("sudo",    27),  ("adm",     4),   ("audio",   29),
        ("video",   44),  ("cdrom",   24),  ("netdev",  109),
        ("plugdev", 46),  ("dialout", 20),  ("input",   105),
    ]
    for grpname, grpid in standard_groups:
        _ensure_group(group_file, gshadow_file, grpname, grpid)
        _add_user_to_group(group_file, grpname, username)

    # ── 10. Disable GDM auto-login (so user sees login screen with their account)
    gdm_conf = os.path.join(root, "etc/gdm3/custom.conf")
    if os.path.exists(gdm_conf):
        try:
            with open(gdm_conf) as f:
                content = f.read()
            import re
            # Disable automatic login entirely
            content = re.sub(r"AutomaticLoginEnable\s*=\s*\S+", "AutomaticLoginEnable=false", content)
            content = re.sub(r"AutomaticLogin\s*=\s*\S+", f"AutomaticLogin={username}", content)
            # Also disable TimedLogin if present
            content = re.sub(r"TimedLoginEnable\s*=\s*\S+", "TimedLoginEnable=false", content)
            with open(gdm_conf, "w") as f:
                f.write(content)
            libcalamares.utils.debug(f"[create-user] GDM auto-login disabled in {gdm_conf}")
        except Exception as e:
            libcalamares.utils.debug(f"[create-user] GDM config warning: {e}")
    else:
        # Create a minimal GDM config with auto-login disabled
        gdm_dir = os.path.dirname(gdm_conf)
        os.makedirs(gdm_dir, exist_ok=True)
        try:
            with open(gdm_conf, "w") as f:
                f.write("[daemon]\nAutomaticLoginEnable=false\n\n[security]\n\n[xdmcp]\n\n[chooser]\n\n[debug]\n")
            libcalamares.utils.debug(f"[create-user] GDM config created at {gdm_conf}")
        except Exception as e:
            libcalamares.utils.debug(f"[create-user] GDM create warning: {e}")

    # ── 11. Remove liveuser from installed target ──────────────────────────────
    for db_file in (passwd_file, shadow_file):
        try:
            with open(db_file) as f:
                lines = f.readlines()
            filtered = [l for l in lines if not l.startswith("liveuser:")]
            with open(db_file, "w") as f:
                f.writelines(filtered)
        except Exception as e:
            libcalamares.utils.debug(f"[create-user] liveuser removal warning ({db_file}): {e}")

    # Remove liveuser from all groups
    try:
        with open(group_file) as f:
            lines = f.readlines()
        new_lines = []
        for line in lines:
            parts = line.rstrip("\n").split(":")
            if len(parts) == 4:
                members = [m for m in parts[3].split(",") if m and m != "liveuser"]
                parts[3] = ",".join(members)
                line = ":".join(parts) + "\n"
            new_lines.append(line)
        with open(group_file, "w") as f:
            f.writelines(new_lines)
    except Exception as e:
        libcalamares.utils.debug(f"[create-user] liveuser group cleanup warning: {e}")

    # Remove liveuser home dir from installed target
    live_home = os.path.join(root, "home", "liveuser")
    if os.path.isdir(live_home):
        try:
            shutil.rmtree(live_home)
            libcalamares.utils.debug(f"[create-user] removed liveuser home: {live_home}")
        except Exception as e:
            libcalamares.utils.debug(f"[create-user] liveuser home removal warning: {e}")

    # ── 12. Remove liveuser sudoers file from installed target ────────────────
    liveuser_sudoers = os.path.join(root, "etc/sudoers.d/liveuser")
    if os.path.exists(liveuser_sudoers):
        try:
            os.remove(liveuser_sudoers)
            libcalamares.utils.debug("[create-user] removed liveuser sudoers file")
        except Exception as e:
            libcalamares.utils.debug(f"[create-user] sudoers cleanup warning: {e}")

    # ── 13. Write sudoers rule for the new user ───────────────────────────────
    sudoers_dir = os.path.join(root, "etc/sudoers.d")
    os.makedirs(sudoers_dir, exist_ok=True)
    sudoers_file = os.path.join(sudoers_dir, "10-solvionyx-user")
    try:
        with open(sudoers_file, "w") as f:
            f.write(f"{username} ALL=(ALL:ALL) ALL\n")
        os.chmod(sudoers_file, 0o440)
        libcalamares.utils.debug(f"[create-user] sudoers rule written for {username}")
    except Exception as e:
        libcalamares.utils.debug(f"[create-user] sudoers write warning: {e}")

    libcalamares.utils.debug(
        f"[create-user] SUCCESS — {username!r} (uid={uid}) created in {root!r}"
    )
    return None  # None = success
