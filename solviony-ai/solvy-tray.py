#!/usr/bin/env python3
"""
Solvy System Tray - Persistent tray icon for quick access
"""

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('Notify', '0.7')
try:
    # Debian/Ubuntu ship only the Ayatana fork's typelib; the original
    # libappindicator3 GIR namespace ('AppIndicator3') does not exist here.
    gi.require_version('AyatanaAppIndicator3', '0.1')
    from gi.repository import AyatanaAppIndicator3 as AppIndicator3
except ValueError:
    gi.require_version('AppIndicator3', '0.1')
    from gi.repository import AppIndicator3
from gi.repository import Gtk, GLib, Notify
import subprocess
import urllib.request
import json

# Solvy's local service moved from 127.0.0.1:8765 to a per-user Unix socket
# under $XDG_RUNTIME_DIR. solvy_endpoint.py carries the reasoning: the service
# is a per-user unit now so it can read the signed-in user's Solviony ID token,
# and a fixed unauthenticated TCP port would have let any local user spend that
# quota and read that conversation history.
import sys
sys.path.insert(0, "/opt/solvionyx-ai")
import solvy_endpoint

class SolvyTray:
    def __init__(self):
        # Initialize notification system
        Notify.init("Solvy")
        
        # Create indicator
        self.indicator = AppIndicator3.Indicator.new(
            "solvy-tray",
            "assistant",
            AppIndicator3.IndicatorCategory.APPLICATION_STATUS
        )
        self.indicator.set_status(AppIndicator3.IndicatorStatus.ACTIVE)
        self.indicator.set_menu(self.create_menu())
        
        # Check service status periodically
        GLib.timeout_add_seconds(5, self.update_status)
        self.update_status()
    
    def create_menu(self):
        """Create the tray menu"""
        menu = Gtk.Menu()
        
        # Quick Ask
        item_quick = Gtk.MenuItem(label="Quick Ask...")
        item_quick.connect("activate", self.quick_ask)
        menu.append(item_quick)
        
        # Open Full App
        item_open = Gtk.MenuItem(label="Open Solvy")
        item_open.connect("activate", self.open_full_app)
        menu.append(item_open)
        
        # Separator
        menu.append(Gtk.SeparatorMenuItem())
        
        # Service status
        self.status_item = Gtk.MenuItem(label="Status: Checking...")
        self.status_item.set_sensitive(False)
        menu.append(self.status_item)
        
        # Separator
        menu.append(Gtk.SeparatorMenuItem())
        
        # Quit
        item_quit = Gtk.MenuItem(label="Quit Tray Icon")
        item_quit.connect("activate", self.quit)
        menu.append(item_quit)
        
        menu.show_all()
        return menu
    
    def update_status(self):
        """Update service status in menu"""
        try:
            data = solvy_endpoint.status()
            providers = data.get('providers', [])
            if providers:
                self.status_item.set_label(f"Status: Ready ({', '.join(providers)})")
                self.indicator.set_icon_full("face-smile", "Solvy is ready")
            else:
                # "demo mode" implied Solvy could still answer. It cannot --
                # every query returns a setup prompt -- so say so.
                self.status_item.set_label("Status: Not set up - sign in with Solviony ID")
                self.indicator.set_icon_full("face-uncertain", "Solvy is not set up")
        except Exception:
            self.status_item.set_label("Status: Service offline")
            self.indicator.set_icon_full("face-sad", "Solvy's service is offline")
        
        return True  # Keep running
    
    def quick_ask(self, widget):
        """Launch quick ask dialog"""
        try:
            subprocess.Popen(["/usr/bin/python3", "/opt/solvionyx-ai/solvy-quick.py"])
        except Exception as e:
            notification = Notify.Notification.new(
                "Solvy Error",
                f"Could not launch quick dialog: {e}",
                "dialog-error"
            )
            notification.show()
    
    def open_full_app(self, widget):
        """Launch full AI assistant"""
        try:
            subprocess.Popen(["/usr/bin/python3", "/opt/solvionyx-ai/ai_launcher.py"])
        except Exception as e:
            notification = Notify.Notification.new(
                "Solvy Error",
                f"Could not launch app: {e}",
                "dialog-error"
            )
            notification.show()
    
    def quit(self, widget):
        """Quit the tray icon"""
        Gtk.main_quit()

def main():
    tray = SolvyTray()
    Gtk.main()

if __name__ == '__main__':
    main()
