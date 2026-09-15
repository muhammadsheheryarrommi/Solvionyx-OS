#!/usr/bin/env python3
"""
Solvy Quick Dialog - Lightweight quick-ask dialog triggered by global hotkey
"""

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('Notify', '0.7')
from gi.repository import Gtk, Gdk, GLib, Notify
import json
import urllib.request
import urllib.error

# Solvy's local service moved from 127.0.0.1:8765 to a per-user Unix socket
# under $XDG_RUNTIME_DIR. solvy_endpoint.py carries the reasoning: the service
# is a per-user unit now so it can read the signed-in user's Solviony ID token,
# and a fixed unauthenticated TCP port would have let any local user spend that
# quota and read that conversation history.
import sys
sys.path.insert(0, "/opt/solvionyx-ai")
import solvy_endpoint

class QuickDialog(Gtk.Window):
    def __init__(self):
        super().__init__(title="Solvy - Quick Ask")
        self.set_default_size(500, 60)
        self.set_position(Gtk.WindowPosition.CENTER)
        self.set_decorated(True)
        self.set_skip_taskbar_hint(False)
        self.set_keep_above(True)
        
        # Initialize notifications
        Notify.init("Solvy")
        
        # Main container
        vbox = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        vbox.set_margin_start(10)
        vbox.set_margin_end(10)
        vbox.set_margin_top(10)
        vbox.set_margin_bottom(10)
        self.add(vbox)
        
        # Input container
        hbox = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=5)
        
        # Input entry
        self.entry = Gtk.Entry()
        self.entry.set_placeholder_text("Ask Solvy anything...")
        self.entry.connect("activate", self.on_ask)
        hbox.pack_start(self.entry, True, True, 0)
        
        # Ask button
        self.ask_button = Gtk.Button(label="Ask")
        self.ask_button.connect("clicked", self.on_ask)
        hbox.pack_start(self.ask_button, False, False, 0)
        
        vbox.pack_start(hbox, True, True, 0)
        
        # Connect Escape key to close
        self.connect("key-press-event", self.on_key_press)
        
        # Auto-focus input field
        GLib.timeout_add(100, self.focus_input)
    
    def focus_input(self):
        """Focus the input field"""
        self.entry.grab_focus()
        return False
    
    def on_key_press(self, widget, event):
        """Handle keyboard shortcuts"""
        if event.keyval == Gdk.KEY_Escape:
            self.destroy()
            Gtk.main_quit()
    
    def on_ask(self, widget):
        """Handle ask button click"""
        query = self.entry.get_text().strip()
        
        if not query:
            return
        
        # Disable input while processing
        self.entry.set_sensitive(False)
        self.ask_button.set_sensitive(False)
        self.entry.set_text("Processing...")
        
        # Query in background
        GLib.idle_add(self.process_query, query)
    
    def process_query(self, query):
        """Process the query and show notification"""
        try:
            result = solvy_endpoint.query(query)
            if result.get('status') == 'success':
                self.show_notification("Solvy", result.get('response', 'No response'))
            elif result.get('reason') == 'not_configured':
                # Not an error the user caused; tell them how to fix it.
                self.show_notification(
                    "Solvy needs setting up",
                    result.get('message', 'Sign in with Solviony ID to use Solvy.'))
            else:
                self.show_notification(
                    "Solvy - Error",
                    result.get('message') or result.get('response') or 'Unknown error')
        except ConnectionError:
            self.show_notification(
                "Solvy is not running",
                "Start it with: systemctl --user start solvionyx-ai.service")
        except Exception as e:
            self.show_notification("Solvy - Error", f"Could not reach service: {e}")
        
        # Close dialog
        self.destroy()
        Gtk.main_quit()
        
        return False
    
    def show_notification(self, title, message):
        """Show desktop notification"""
        notification = Notify.Notification.new(title, message, "dialog-information")
        notification.set_timeout(10000)  # 10 seconds
        notification.show()

def main():
    win = QuickDialog()
    win.connect("destroy", Gtk.main_quit)
    win.show_all()
    Gtk.main()

if __name__ == '__main__':
    main()
