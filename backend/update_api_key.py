#!/usr/bin/env python3
"""
Update the API key configuration on the cloud server.
Run this script on your cloud server.
"""
import sqlite3
import os

DB_PATH = os.getenv("DB_PATH", "./paper_reader.db")

NEW_API_KEY = "sk-AmhDss48n8bUDsJw5C5iMzQH4dldyqYGwVGZLLEVLEzkreye"
NEW_BASE_URL = "https://rsxermu666.cn/openai"
NEW_MODEL = "gpt-5.4"

def update_api_key(db_path: str):
    conn = sqlite3.connect(db_path)
    cursor = conn.cursor()

    # Check current keys
    cursor.execute('SELECT id, name, provider, base_url, model, is_active FROM api_keys')
    print("Current API keys:")
    for row in cursor.fetchall():
        print(f"  ID={row[0]}, name={row[1]}, provider={row[2]}, base_url={row[3]}, model={row[4]}, active={row[5]}")

    # Update all existing keys to use the new configuration
    # Or insert a new key if none exist
    cursor.execute('SELECT COUNT(*) FROM api_keys WHERE name LIKE "%rsxermu666%" AND pool_type = "shared"')
    has_shared = cursor.fetchone()[0] > 0

    if has_shared:
        # Update the existing shared rsxermu666 key
        cursor.execute('''
            UPDATE api_keys
            SET api_key = ?, base_url = ?, model = ?, provider = 'openai-chat', is_active = 1, daily_used = 0
            WHERE name LIKE "%rsxermu666%" AND pool_type = "shared"
            ORDER BY id LIMIT 1
        ''', (NEW_API_KEY, NEW_BASE_URL, NEW_MODEL))
        print(f"\nUpdated {cursor.rowcount} key(s)")
    else:
        # Insert a new shared key
        cursor.execute('''
            INSERT INTO api_keys (name, provider, base_url, api_key, model, daily_limit, pool_type, is_active)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ''', ("rsxermu666-共享", "openai", NEW_BASE_URL, NEW_API_KEY, NEW_MODEL, 100, "shared", 1))
        print(f"\nInserted new key with ID={cursor.lastrowid}")

    # Disable miaomiaocode key (out of balance)
    cursor.execute('UPDATE api_keys SET is_active = 0 WHERE name LIKE "%miaomiaocode%"')
    print(f"Disabled {cursor.rowcount} miaomiaocode key(s)")

    # Verify update
    print("\nVerifying update:")
    cursor.execute('SELECT id, name, api_key, is_active FROM api_keys WHERE is_active = 1')
    for row in cursor.fetchall():
        masked_key = row[2][:10] + "..." if len(row[2]) > 10 else "***"
        print(f"  ID={row[0]}, name={row[1]}, key={masked_key}, active={row[3]}")

    conn.commit()
    conn.close()
    print("\nDone!")

def test_api_key():
    """Test if the new API key works"""
    import httpx
    print(f"\nTesting API key...")
    try:
        resp = httpx.post(
            f"{NEW_BASE_URL}/v1/responses",
            headers={
                "Authorization": f"Bearer {NEW_API_KEY}",
                "Content-Type": "application/json"
            },
            json={
                "model": NEW_MODEL,
                "input": [{"type": "message", "role": "user", "content": [{"type": "input_text", "text": "回复'测试成功'"}]}]
            },
            timeout=30
        )
        if resp.status_code == 200:
            print("✅ API key works!")
            return True
        else:
            print(f"❌ API returned status {resp.status_code}: {resp.text[:200]}")
            return False
    except Exception as e:
        print(f"❌ API test failed: {e}")
        return False

if __name__ == "__main__":
    update_api_key(DB_PATH)
    test_api_key()
