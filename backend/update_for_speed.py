#!/usr/bin/env python3
"""
Update the API key configuration on the cloud server for optimized speed.
Run this script on your cloud server.
"""
import sqlite3
import os
import subprocess

DB_PATH = os.getenv("DB_PATH", "./paper_reader.db")

def update_config(db_path: str):
    conn = sqlite3.connect(db_path)
    cursor = conn.cursor()

    # Check current keys
    cursor.execute('SELECT id, name, provider, base_url, model, is_active FROM api_keys')
    print("Current API keys:")
    for row in cursor.fetchall():
        print(f"  ID={row[0]}, name={row[1]}, provider={row[2]}, base_url={row[3]}, model={row[4]}, active={row[5]}")

    # Update rsxermu666 key to use openai-chat provider (faster /v1/chat/completions endpoint)
    cursor.execute('''
        UPDATE api_keys
        SET provider = 'openai-chat', is_active = 1
        WHERE name LIKE "%rsxermu666%" AND pool_type = "shared"
    ''')
    print(f"\nUpdated {cursor.rowcount} key(s) to use openai-chat provider")

    conn.commit()
    conn.close()
    print("Config update done!")

def update_code():
    """Update the api_keys.py file with optimized settings"""
    script_dir = os.path.dirname(os.path.abspath(__file__))
    api_keys_file = os.path.join(script_dir, "app", "api_keys.py")

    if not os.path.exists(api_keys_file):
        print(f"Warning: {api_keys_file} not found, skipping code update")
        return

    with open(api_keys_file, 'r') as f:
        content = f.read()

    # Check if already updated
    if 'reasoning_effort' in content:
        print("Code already has reasoning_effort optimization")
        return

    # Add reasoning_effort to the openai-chat section
    old_code = '''            payload = {
                "model": key.model,
                "messages": chat_messages,
            }'''

    new_code = '''            # Build payload with speed optimizations
            payload = {
                "model": key.model,
                "messages": chat_messages,
            }
            # Add reasoning_effort for Codex API to speed up responses
            if "gpt-5" in key.model.lower() or "gpt4" in key.model.lower():
                payload["reasoning_effort"] = "low"'''

    content = content.replace(old_code, new_code)

    with open(api_keys_file, 'w') as f:
        f.write(content)

    print("Code updated with reasoning_effort optimization")

if __name__ == "__main__":
    update_config(DB_PATH)
    update_code()
    print("\nRestart the backend service to apply changes!")
