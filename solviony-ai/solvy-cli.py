#!/usr/bin/env python3
"""
Solvy CLI - Command-line interface for Solvionyx AI Assistant
Usage: solvy "your question here"
"""

import sys
import json
import urllib.request
import urllib.error

SERVICE_URL = "http://127.0.0.1:8765"

def query_ai(prompt):
    """Send query to AI service and return response"""
    try:
        # Check if service is running
        health_req = urllib.request.Request(f"{SERVICE_URL}/health")
        urllib.request.urlopen(health_req, timeout=2)
    except:
        print("❌ Error: Solvy service is not running")
        print("   Start it with: sudo systemctl start solvionyx-ai.service")
        return None
    
    # Send query
    try:
        data = json.dumps({"prompt": prompt}).encode('utf-8')
        req = urllib.request.Request(
            f"{SERVICE_URL}/query",
            data=data,
            headers={'Content-Type': 'application/json'}
        )
        
        response = urllib.request.urlopen(req, timeout=30)
        result = json.loads(response.read().decode('utf-8'))
        
        if result.get('status') == 'success':
            return result.get('response', 'No response')
        else:
            return f"❌ Error: {result.get('response', 'Unknown error')}"
            
    except urllib.error.URLError as e:
        return f"❌ Network error: {e}"
    except Exception as e:
        return f"❌ Error: {e}"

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
