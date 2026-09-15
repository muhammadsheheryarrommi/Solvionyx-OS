#!/usr/bin/env python3
"""
Solvy CLI - Command-line interface for Solvionyx AI Assistant
Usage: solvy "your question here"
"""

# Solvy's local service moved from 127.0.0.1:8765 to a per-user Unix socket
# under $XDG_RUNTIME_DIR. solvy_endpoint.py carries the reasoning: the service
# is a per-user unit now so it can read the signed-in user's Solviony ID token,
# and a fixed unauthenticated TCP port would have let any local user spend that
# quota and read that conversation history.
import sys
sys.path.insert(0, "/opt/solvionyx-ai")
import solvy_endpoint


def query_ai(prompt):
    """Send query to AI service and return response"""
    try:
        result = solvy_endpoint.query(prompt)
    except ConnectionError:
        print("Solvy's AI service is not running.")
        print("   Start it with: systemctl --user start solvionyx-ai.service")
        return None
    except Exception as e:
        return f"Error: {e}"

    if result.get('status') == 'success':
        return result.get('response', 'No response')
    # The unconfigured case is not an error the user caused -- say what to do
    # about it rather than printing a failure.
    if result.get('reason') == 'not_configured':
        return result.get('message', 'Solvy is not set up yet.')
    return f"Error: {result.get('message') or result.get('response') or 'Unknown error'}"

def main():
    if len(sys.argv) < 2:
        print("Solvy - Your AI Assistant")
        print()
        print("Usage:")
        print("  solvy \"your question here\"")
        print("  solvy 'how to install docker?'")
        print()
        print("Examples:")
        print("  solvy \"what is my IP address?\"")
        print("  solvy \"explain what is Linux\"")
        print("  solvy \"create a bash script to backup files\"")
        sys.exit(1)
    
    # Join all arguments into one prompt
    prompt = ' '.join(sys.argv[1:])
    
    print(f"🤖 Solvy: Processing your query...")
    print()
    
    response = query_ai(prompt)
    
    if response:
        print(response)
        print()

if __name__ == '__main__':
    main()
