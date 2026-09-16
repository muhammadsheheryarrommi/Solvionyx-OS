#!/usr/bin/env python3
"""
Solvionyx AI Launcher - Simple GUI client
"""

import json
import sys
import threading
from urllib.request import Request, urlopen
from urllib.error import URLError

try:
    import gi
    gi.require_version('Gtk', '3.0')
    gi.require_version('Notify', '0.7')
    from gi.repository import Gtk, GLib, Notify
except ImportError:
    print("ERROR: GTK3 not available")
    sys.exit(1)

# Solvy's local service moved from 127.0.0.1:8765 to a per-user Unix socket
# under $XDG_RUNTIME_DIR. solvy_endpoint.py carries the reasoning: the service
# is a per-user unit now so it can read the signed-in user's Solviony ID token,
# and a fixed unauthenticated TCP port would have let any local user spend that
# quota and read that conversation history.
import sys
sys.path.insert(0, "/opt/solvionyx-ai")
import solvy_endpoint

class AIAssistantWindow(Gtk.Window):
    def __init__(self, initial_prompt=None):
        super().__init__(title="Solvy")
        self._initial_prompt = initial_prompt
        self.set_default_size(600, 500)
        self.set_position(Gtk.WindowPosition.CENTER)
        
        # Initialize notifications
        Notify.init("Solvy")
        
        # Main container
        vbox = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        vbox.set_margin_start(10)
        vbox.set_margin_end(10)
        vbox.set_margin_top(10)
        vbox.set_margin_bottom(10)
        self.add(vbox)
        
        # Status label
        self.status_label = Gtk.Label()
        self.status_label.set_markup("<b>Checking service status...</b>")
        vbox.pack_start(self.status_label, False, False, 0)
        
        # Response text view
        scroll = Gtk.ScrolledWindow()
        scroll.set_vexpand(True)
        self.response_view = Gtk.TextView()
        self.response_view.set_editable(False)
        self.response_view.set_wrap_mode(Gtk.WrapMode.WORD)
        self.response_buffer = self.response_view.get_buffer()
        scroll.add(self.response_view)
        vbox.pack_start(scroll, True, True, 0)
        
        # Input area
        hbox = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=5)
        self.input_entry = Gtk.Entry()
        self.input_entry.set_placeholder_text("Ask me anything...")
        self.input_entry.connect("activate", self.on_send)
        hbox.pack_start(self.input_entry, True, True, 0)
        
        send_btn = Gtk.Button(label="Send")
        send_btn.connect("clicked", self.on_send)
        hbox.pack_start(send_btn, False, False, 0)
        vbox.pack_start(hbox, False, False, 0)
        
        # Check service on startup, OFF the GTK thread.
        #
        # ensure_running() shells out to systemctl and then waits for the
        # socket -- up to ~25 seconds in the worst case. Run on the main loop
        # (which is what GLib.timeout_add does) that froze the window solid
        # while it said "Checking service status...", which is the same
        # mistake on_send() already had to be moved off the main loop for.
        self.status_label.set_markup("<b>Status:</b> Starting Solvy...")
        threading.Thread(target=self._check_service_worker, daemon=True).start()

        # A question handed in on the command line -- this is how the desktop's
        # "Ask Solvy anything..." bar and the shell search provider open Solvy
        # with something already asked, instead of dumping the user in an empty
        # window and making them retype it.
        #
        # Queued rather than sent inline: on_send() reads the entry, and the
        # entry does not exist until __init__ has finished building it.
        if self._initial_prompt:
            self.input_entry.set_text(self._initial_prompt)
            GLib.idle_add(self.on_send, None)

    def _check_service_worker(self):
        """Runs off the GTK thread; every UI touch goes back through idle_add."""
        try:
            # Bring the service up if it is merely stopped, rather than
            # reporting a failure the user has to fix by hand.
            solvy_endpoint.ensure_running()
            data = solvy_endpoint.status()
        except Exception:
            GLib.idle_add(
                self.status_label.set_markup,
                "<b>Status:</b> <span color='red'>Service not running</span>\n"
                "systemctl --user status solvionyx-ai.service")
            return

        providers = data.get('providers', [])
        if providers:
            GLib.idle_add(
                self.status_label.set_markup,
                "<b>Status:</b> <span color='green'>Ready</span> | "
                f"<b>Provider:</b> {', '.join(providers)}")
        else:
            GLib.idle_add(
                self.status_label.set_markup,
                "<b>Status:</b> <span color='orange'>Not set up</span>\n"
                "Sign in with Solviony ID, or add your own API key.")
    
    def on_send(self, widget):
        """Send query to AI service"""
        prompt = self.input_entry.get_text().strip()
        if not prompt:
            return
        
        self.input_entry.set_text("")
        self.response_buffer.set_text(f"You: {prompt}\n\nThinking...")

        # On a WORKER THREAD, not GLib.timeout_add.
        #
        # timeout_add runs the callback on the GTK main loop, and
        # solvy_endpoint.query() blocks for up to REQUEST_TIMEOUT seconds
        # waiting on the model. That froze the whole window -- GNOME put up
        # "Solvy is not responding / Force Quit or Wait" while the text still
        # read "Thinking...". Same mistake the sign-in dialog avoided.
        threading.Thread(target=self._query_worker, args=(prompt,),
                         daemon=True).start()

    def _query_worker(self, prompt):
        """Runs off the GTK thread; every UI touch goes back through idle_add."""
        try:
            result = solvy_endpoint.query(prompt)
        except ConnectionError:
            GLib.idle_add(
                self.response_buffer.set_text,
                f"You: {prompt}\n\nSolvy's service is not running.\n"
                "Start it with: systemctl --user start solvionyx-ai.service")
            return
        except Exception as e:
            GLib.idle_add(self.response_buffer.set_text,
                          f"You: {prompt}\n\nError: {e}")
            return
        GLib.idle_add(self._show_result, prompt, result)

    def _show_result(self, prompt, result):
        """Back on the GTK thread."""
        try:

            if result.get('status') == 'success':
                provider = result.get('provider', 'unknown')
                response_text = result.get('response', '')
                self.response_buffer.set_text(
                    f"You: {prompt}\n\nSolvy ({provider}):\n{response_text}")

                # Send notification if window not focused
                if not self.is_active():
                    notification = Notify.Notification.new(
                        "Solvy Response",
                        response_text[:200] + ("..." if len(response_text) > 200 else ""),
                        "dialog-information"
                    )
                    notification.show()
            elif result.get('reason') == 'not_configured':
                # Not a failure -- Solvy has simply never been set up. Say what
                # to do, and do not point at /etc/solvionyx/ai.env any more:
                # signing in with Solviony ID is the supported path and needs
                # no key at all.
                self.response_buffer.set_text(
                    f"You: {prompt}\n\n"
                    + result.get('message', 'Solvy is not set up yet.'))
            else:
                self.response_buffer.set_text(
                    f"You: {prompt}\n\nError: "
                    + (result.get('message') or 'Unknown error'))

        except Exception as e:
            self.response_buffer.set_text(f"You: {prompt}\n\nError: {e}")

        return False

def main():
    # argparse rather than reading sys.argv[1] directly, so "--ask" is the
    # documented contract and a stray argument cannot be mistaken for a
    # question. Nothing here is ever passed to a shell.
    import argparse
    parser = argparse.ArgumentParser(
        prog="solvy", description="Solvy, the Solvionyx OS assistant")
    parser.add_argument("--ask", metavar="TEXT", default=None,
                        help="open with this question already asked")
    args, _unknown = parser.parse_known_args()

    win = AIAssistantWindow(initial_prompt=args.ask)
    win.connect("destroy", Gtk.main_quit)
    win.show_all()
    Gtk.main()

if __name__ == '__main__':
    main()
