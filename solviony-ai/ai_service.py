#!/usr/bin/env python3
"""
Solvionyx AI Background Service
Minimal AI assistant service with OpenAI/Gemini support
"""

import os
import sys
import json
import time
import logging
from http.server import HTTPServer, BaseHTTPRequestHandler
from urllib.request import Request, urlopen
from urllib.error import URLError, HTTPError

# Configure logging
logging.basicConfig(
    level=logging.INFO,
    format='%(asctime)s - %(levelname)s - %(message)s',
    handlers=[
        logging.FileHandler('/var/log/solvionyx-ai.log'),
        logging.StreamHandler()
    ]
)

logger = logging.getLogger(__name__)

# Load API keys from environment
OPENAI_API_KEY = os.getenv('OPENAI_API_KEY', '')
GEMINI_API_KEY = os.getenv('GEMINI_API_KEY', '')
SERVICE_PORT = int(os.getenv('SERVICE_PORT', '8765'))

class AIService:
    """Minimal AI service handler"""
    
    def __init__(self):
        self.providers = []
        if OPENAI_API_KEY:
            self.providers.append('openai')
        if GEMINI_API_KEY:
            self.providers.append('gemini')
        
        if not self.providers:
            logger.warning("No API keys configured. Service running in demo mode.")
    
    def query_openai(self, prompt):
        """Query OpenAI API"""
        try:
            data = json.dumps({
                "model": "gpt-3.5-turbo",
                "messages": [{"role": "user", "content": prompt}],
                "max_tokens": 150
            }).encode('utf-8')
            
            req = Request(
                'https://api.openai.com/v1/chat/completions',
                data=data,
                headers={
                    'Authorization': f'Bearer {OPENAI_API_KEY}',
                    'Content-Type': 'application/json'
                }
            )
            
            with urlopen(req, timeout=10) as response:
                result = json.loads(response.read().decode('utf-8'))
                return result['choices'][0]['message']['content']
        
        except (URLError, HTTPError) as e:
            logger.error(f"OpenAI API error: {e}")
            return None
        except Exception as e:
            logger.error(f"OpenAI unexpected error: {e}")
            return None
    
    def query_gemini(self, prompt):
        """Query Google Gemini API"""
        try:
            data = json.dumps({
                "contents": [{
                    "parts": [{"text": prompt}]
                }]
            }).encode('utf-8')
            
            url = f'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key={GEMINI_API_KEY}'
            
            req = Request(
                url,
                data=data,
                headers={'Content-Type': 'application/json'}
            )
            
            with urlopen(req, timeout=30) as response:
                response_text = response.read().decode('utf-8')
                logger.info(f"Gemini raw response: {response_text[:200]}")
                result = json.loads(response_text)
                
                # Handle different response formats
                if 'candidates' in result and len(result['candidates']) > 0:
                    candidate = result['candidates'][0]
                    if 'content' in candidate and 'parts' in candidate['content']:
                        return candidate['content']['parts'][0]['text']
                
                logger.error(f"Unexpected Gemini response format: {result}")
                return None
        
        except HTTPError as e:
            error_body = e.read().decode('utf-8')
            logger.error(f"Gemini HTTP error {e.code}: {error_body}")
            return None
        except URLError as e:
            logger.error(f"Gemini network error: {e}")
            return None
        except Exception as e:
            logger.error(f"Gemini unexpected error: {e}")
            return None
    
    def process_query(self, prompt):
        """Process query with available provider"""
        if not self.providers:
            return {"status": "error", "message": "No API keys configured"}
        
        # Try OpenAI first, then Gemini
        if 'openai' in self.providers:
            response = self.query_openai(prompt)
            if response:
                return {"status": "success", "provider": "openai", "response": response}
        
        if 'gemini' in self.providers:
            response = self.query_gemini(prompt)
            if response:
                return {"status": "success", "provider": "gemini", "response": response}
        
        return {"status": "error", "message": "All providers failed"}

class RequestHandler(BaseHTTPRequestHandler):
    """HTTP request handler for AI service"""
    
    ai_service = AIService()
    
    def log_message(self, format, *args):
        """Override to use logging"""
        logger.info(f"{self.address_string()} - {format % args}")
    
    def do_GET(self):
        """Handle GET requests"""
        if self.path == '/health':
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.end_headers()
            response = {
                "status": "running",
                "providers": self.ai_service.providers
            }
            self.wfile.write(json.dumps(response).encode())
        else:
            self.send_response(404)
            self.end_headers()
    
    def do_POST(self):
        """Handle POST requests"""
        if self.path == '/query':
            try:
                content_length = int(self.headers['Content-Length'])
                post_data = self.rfile.read(content_length)
                request_data = json.loads(post_data.decode('utf-8'))
                
                prompt = request_data.get('prompt', '')
                if not prompt:
                    self.send_response(400)
                    self.send_header('Content-Type', 'application/json')
                    self.end_headers()
                    self.wfile.write(json.dumps({"error": "No prompt provided"}).encode())
                    return
                
                result = self.ai_service.process_query(prompt)
                
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.end_headers()
                self.wfile.write(json.dumps(result).encode())
            
            except Exception as e:
                logger.error(f"Request processing error: {e}")
                self.send_response(500)
                self.send_header('Content-Type', 'application/json')
                self.end_headers()
                self.wfile.write(json.dumps({"error": str(e)}).encode())
        else:
            self.send_response(404)
            self.end_headers()

def main():
    """Main service entry point"""
    logger.info("Starting Solvionyx AI Service...")
    logger.info(f"Service port: {SERVICE_PORT}")
    logger.info(f"Configured providers: {RequestHandler.ai_service.providers}")
    
    # Wait for network (max 30 seconds)
    for i in range(30):
        try:
            with urlopen('https://www.google.com', timeout=2) as response:
                logger.info("Network available")
                break
        except:
            if i == 0:
                logger.info("Waiting for network...")
            time.sleep(1)
    else:
        logger.warning("Network not available, continuing anyway")
    
    # Start HTTP server
    try:
        server = HTTPServer(('127.0.0.1', SERVICE_PORT), RequestHandler)
        logger.info(f"Service listening on http://127.0.0.1:{SERVICE_PORT}")
        logger.info("Service ready")
        server.serve_forever()
    except KeyboardInterrupt:
        logger.info("Service stopped by user")
    except Exception as e:
        logger.error(f"Service error: {e}")
        sys.exit(1)

if __name__ == '__main__':
    main()
