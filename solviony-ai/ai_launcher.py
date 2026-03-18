#!/usr/bin/env python3
"""
Solvionyx AI Launcher - Simple GUI client
"""

import json
import sys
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

SERVICE_URL = "http://127.0.0.1:8765"

class AIAssistantWindow(Gtk.Window):
    def __init__(self):
        super().__init__(title="Solvy")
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
        
        # Check service on startup
        GLib.timeout_add(100, self.check_service)
    
    def check_service(self):
        """Check if AI service is running"""
        try:
            req = Request(f"{SERVICE_URL}/health")
            with urlopen(req, timeout=2) as response:
                data = json.loads(response.read().decode())
                providers = ", ".join(data.get('providers', [])) or "None (demo mode)"
                self.status_label.set_markup(f"<b>Status:</b> <span color='green'>Connected</span> | <b>Providers:</b> {providers}")
                return False
        except Exception as e:
            self.status_label.set_markup(f"<b>Status:</b> <span color='red'>Service not available</span>\nPlease configure API keys in /etc/solvionyx/ai.env")
            return False
    
    def on_send(self, widget):
        """Send query to AI service"""
        prompt = self.input_entry.get_text().strip()
        if not prompt:
            return
        
        self.input_entry.set_text("")
        self.response_buffer.set_text(f"You: {prompt}\n\nThinking...")
        
        GLib.timeout_add(100, self.query_ai, prompt)
    
    def query_ai(self, prompt):
        """Query AI service"""
        try:
            data = json.dumps({"prompt": prompt}).encode('utf-8')
            req = Request(
                f"{SERVICE_URL}/query",
                data=data,
                headers={'Content-Type': 'application/json'}
            )
            
            with urlopen(req, timeout=30) as response:
                result = json.loads(response.read().decode())
                
                if result.get('status') == 'success':
                    provider = result.get('provider', 'unknown')
                    response_text = result.get('response', '')
                    self.response_buffer.set_text(f"You: {prompt}\n\nAI ({provider}):\n{response_text}")
                    
                    # Send notification if window not focused
                    if not self.is_active():
                        notification = Notify.Notification.new(
                            "Solvy Response",
                            response_text[:200] + ("..." if len(response_text) > 200 else ""),
                            "dialog-information"
                        )
                        notification.show()
                else:
                    error_msg = result.get('message', 'Unknown error')
                    self.response_buffer.set_text(f"You: {prompt}\n\nError: {error_msg}\n\nPlease configure API keys in /etc/solvionyx/ai.env")
        
        except URLError as e:
            self.response_buffer.set_text(f"You: {prompt}\n\nError: Service not available.\nPlease check if solvionyx-ai.service is running.")
        except Exception as e:
            self.response_buffer.set_text(f"You: {prompt}\n\nError: {str(e)}")
        
        return False

def main():
    win = AIAssistantWindow()
    win.connect("destroy", Gtk.main_quit)
    win.show_all()
    Gtk.main()

if __name__ == '__main__':
    main()
