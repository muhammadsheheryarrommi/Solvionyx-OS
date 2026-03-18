#!/bin/bash
# Configure GNOME keyboard shortcut for Solvy Quick Ask
# This script sets up Ctrl+Alt+A to launch the quick dialog

# Get the current user (important when run as root/sudo)
REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME=$(eval echo ~$REAL_USER)

# Function to set gsettings for the user
set_user_gsetting() {
    sudo -u "$REAL_USER" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u $REAL_USER)/bus" \
        gsettings "$@"
}

echo "Configuring Solvy keyboard shortcut (Ctrl+Alt+A)..."

# Find an available custom keybinding slot
for i in {0..20}; do
    BINDING_PATH="/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom$i/"
    
    # Check if this slot is empty
    EXISTING_NAME=$(set_user_gsetting get org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:$BINDING_PATH name 2>/dev/null)
    
    if [ -z "$EXISTING_NAME" ] || [ "$EXISTING_NAME" = "''" ]; then
        # Found empty slot
        echo "Using keybinding slot: custom$i"
        
        # Set the keybinding
        set_user_gsetting set org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:$BINDING_PATH name "'Solvy Quick Ask'"
        set_user_gsetting set org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:$BINDING_PATH command "'/usr/bin/python3 /opt/solvionyx-ai/solvy-quick.py'"
        set_user_gsetting set org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:$BINDING_PATH binding "'<Primary><Alt>a'"
        
        # Add to the list of custom keybindings
        CURRENT_BINDINGS=$(set_user_gsetting get org.gnome.settings-daemon.plugins.media-keys custom-keybindings)
        
        if [ "$CURRENT_BINDINGS" = "@as []" ]; then
            # No existing bindings
            set_user_gsetting set org.gnome.settings-daemon.plugins.media-keys custom-keybindings "['$BINDING_PATH']"
        else
            # Add to existing bindings if not already there
            if ! echo "$CURRENT_BINDINGS" | grep -q "$BINDING_PATH"; then
                NEW_BINDINGS=$(echo "$CURRENT_BINDINGS" | sed "s/]/, '$BINDING_PATH']/")
                set_user_gsetting set org.gnome.settings-daemon.plugins.media-keys custom-keybindings "$NEW_BINDINGS"
            fi
        fi
        
        echo "✓ Keyboard shortcut configured: Ctrl+Alt+A"
        exit 0
    fi
done

echo "✗ Warning: Could not find available keybinding slot"
exit 1
