import os
from dotenv import load_dotenv

# override=True: don't let ambient shell env vars (e.g. from a dev harness)
# silently hijack this service's own relay credentials.
load_dotenv(override=True)

RELAY_BASE_URL = os.getenv("RELAY_BASE_URL", "https://codex.miaomiaocode.com")
RELAY_API_KEY = os.getenv("RELAY_API_KEY", "")
RELAY_MODEL = os.getenv("RELAY_MODEL", "gpt-5.4")

APPLE_BUNDLE_ID = os.getenv("APPLE_BUNDLE_ID", "com.heo.PaperReader")
APPLE_TEAM_ID = os.getenv("APPLE_TEAM_ID", "3TT2U862VL")
SESSION_JWT_SECRET = os.getenv("SESSION_JWT_SECRET", "")
SESSION_TOKEN_DAYS = 30

DB_PATH = os.getenv("DB_PATH", "./paper_reader.db")
