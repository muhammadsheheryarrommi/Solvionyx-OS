#!/usr/bin/env python3
"""First-run Solvy AI provider setup. Appears once, right after account
creation (apply-setup touches FIRST_BOOT_FLAG) -- see this dialog's own
.desktop file and Milestone 3's install block in build/builder_v6_ultra.sh.

Milestone 3, Task 1: writes to the single /etc/solvionyx/ai.env path
ai_service.py reads, via the solvy-ai-set-keys pkexec helper -- writing
that file (or removing this dialog's own autostart entry / the first-boot
flag) directly was never actually possible running as a regular user; both
live under root-owned paths. The old per-key-file scheme this dialog used
to write to (/etc/solvionyx/ai/keys/*.key, read by the now-deleted
solvy-env.sh) had the exact same unfixed privilege gap.
"""
import os
import subprocess
from gi.repository import Gtk

FIRST_BOOT_FLAG = "/var/lib/solvionyx/first-boot"
SET_KEYS_HELPER = "/usr/libexec/solvionyx-ai/set-keys"


class SolvyOnboarding(Gtk.Window):
    def __init__(self):
        super().__init__(title="Solvy Setup")
        self.set_border_width(16)
        self.set_default_size(520, 280)
        self.set_position(Gtk.WindowPosition.CENTER)

        grid = Gtk.Grid(column_spacing=12, row_spacing=12)
        self.add(grid)

        header = Gtk.Label(label="Configure Solvy AI Providers")
        header.set_xalign(0)
        header.get_style_context().add_class("title-1")

        description = Gtk.Label(
            label=(
                "Enter your API keys below. They are stored locally on your system\n"
                "and are never uploaded or shared. You may skip this step."
            ),
            xalign=0
        )

        self.openai_entry = Gtk.Entry()
        self.openai_entry.set_visibility(False)
        self.openai_entry.set_placeholder_text("OpenAI API Key")

        self.gemini_entry = Gtk.Entry()
        self.gemini_entry.set_visibility(False)
        self.gemini_entry.set_placeholder_text("Google Gemini API Key")

        self.error_label = Gtk.Label(label="")
        self.error_label.set_xalign(0)

        save_button = Gtk.Button(label="Save and Continue")
        save_button.connect("clicked", self.on_save)

        skip_button = Gtk.Button(label="Skip")
        skip_button.connect("clicked", self.on_skip)

        grid.attach(header, 0, 0, 2, 1)
        grid.attach(description, 0, 1, 2, 1)

        grid.attach(Gtk.Label(label="OpenAI"), 0, 2, 1, 1)
        grid.attach(self.openai_entry, 1, 2, 1, 1)

        grid.attach(Gtk.Label(label="Gemini"), 0, 3, 1, 1)
        grid.attach(self.gemini_entry, 1, 3, 1, 1)

        grid.attach(self.error_label, 0, 4, 2, 1)
        grid.attach(save_button, 0, 5, 1, 1)
        grid.attach(skip_button, 1, 5, 1, 1)

    def on_save(self, _):
        openai_key = self.openai_entry.get_text().strip()
        gemini_key = self.gemini_entry.get_text().strip()

        env_lines = []
        if openai_key:
            env_lines.append(f"OPENAI_API_KEY={openai_key}\n")
        if gemini_key:
            env_lines.append(f"GEMINI_API_KEY={gemini_key}\n")

        try:
            # input= pipes the env content over stdin -- never argv, so
            # keys never appear in a process listing while this runs.
            subprocess.run(
                ["pkexec", SET_KEYS_HELPER],
                input="".join(env_lines).encode(),
                check=True,
                timeout=15,
            )
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired, FileNotFoundError) as exc:
            self.error_label.set_markup(
                f"<span color='red'>Could not save keys: {exc}</span>"
            )
            return

        Gtk.main_quit()

    def on_skip(self, _):
        try:
            subprocess.run(["pkexec", SET_KEYS_HELPER, "--skip"], check=True, timeout=15)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired, FileNotFoundError):
            pass  # best-effort cleanup -- not worth blocking "Skip" over
        Gtk.main_quit()


def main():
    if not os.path.exists(FIRST_BOOT_FLAG):
        return

    win = SolvyOnboarding()
    win.connect("destroy", Gtk.main_quit)
    win.show_all()
    Gtk.main()


if __name__ == "__main__":
    main()
