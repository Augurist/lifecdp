import webbrowser
import urllib.parse
from http.server import HTTPServer, BaseHTTPRequestHandler
import requests

# Your credentials
CLIENT_ID = '64f9d661d644a7838b304f19dd84280cfd165defeb74c7f22b2ddacd94d6d908'
CLIENT_SECRET = 'e1c98001380684fb36ef4de53e8753a33cd88466d6e9a8d055be6678b86af9eb'
REDIRECT_URI = 'http://localhost:8888/callback/withings'  # Changed to 8888

# Step 1: Create authorization URL
auth_params = {
    'response_type': 'code',
    'client_id': CLIENT_ID,
    'redirect_uri': REDIRECT_URI,
    'scope': 'user.info',
    'state': 'test123'
}

auth_url = 'https://account.withings.com/oauth2_user/authorize2?' + urllib.parse.urlencode(auth_params)

print(f"Opening browser for authorization...")
print(f"URL: {auth_url}\n")

# Simple HTTP server to catch the callback
class CallbackHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header('Content-type', 'text/html')
        self.end_headers()
        self.wfile.write(b'<html><body><h1>Authorization received! You can close this window.</h1></body></html>')
        
        # Extract the code from the URL
        query = urllib.parse.urlparse(self.path).query
        params = urllib.parse.parse_qs(query)
        
        if 'code' in params:
            code = params['code'][0]
            print(f"\nReceived authorization code: {code}")
            
            # Step 2: Exchange code for token
            token_url = 'https://wbsapi.withings.net/v2/oauth2'
            token_data = {
                'action': 'requesttoken',
                'grant_type': 'authorization_code',
                'client_id': CLIENT_ID,
                'client_secret': CLIENT_SECRET,
                'code': code,
                'redirect_uri': REDIRECT_URI
            }
            
            print("\nExchanging code for token...")
            response = requests.post(token_url, data=token_data)
            
            if response.status_code == 200:
                token_response = response.json()
                if token_response.get('status') == 0:
                    body = token_response.get('body', {})
                    print("\n✅ SUCCESS!")
                    print(f"Access Token: {body.get('access_token')}")
                    print(f"Refresh Token: {body.get('refresh_token')}")
                    print(f"Expires in: {body.get('expires_in')} seconds")
                    print("\nSave these tokens in your .env file:")
                    print(f"WITHINGS_ACCESS_TOKEN={body.get('access_token')}")
                    print(f"WITHINGS_REFRESH_TOKEN={body.get('refresh_token')}")
                else:
                    print(f"Error: {token_response}")
            else:
                print(f"Error: {response.text}")
    
    def log_message(self, format, *args):
        return  # Suppress log messages

# Start local server on port 8888
httpd = HTTPServer(('localhost', 8888), CallbackHandler)  # Changed to 8888

# Open browser
webbrowser.open(auth_url)

print("Waiting for callback on http://localhost:8888...")
httpd.handle_request()  # Handle one request then exit
