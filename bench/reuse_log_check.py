"""Exercise the server's prefix-reuse paths so its "[req]" log lines can be checked (cold / reuse / full).

   python -I bench/reuse_log_check.py <port>

1. system + question A                         -> cold (or full) : whole prompt prefilled
2. 1 + assistant answer (incl. reasoning) + Q2  -> reuse          : only the new turn prefilled
3. system + question B                         -> full           : diverges after the system prompt (common > 0)
"""
import json
import sys
import urllib.request

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8086
URL = f'http://127.0.0.1:{PORT}/v1/chat/completions'
SYSTEM = ('You are a careful senior software engineer. ' * 40).strip()


def chat(messages):
    body = json.dumps({'model': 'qwen4-35b-a3b', 'messages': messages, 'max_tokens': 64, 'temperature': 0,
                       'chat_template_kwargs': {'enable_thinking': False}}).encode()
    req = urllib.request.Request(URL, body, {'Content-Type': 'application/json', 'User-Agent': 'reuse-log-check/1'})
    with urllib.request.urlopen(req, timeout=300) as r:
        out = json.load(r)
    t = out.get('timings', {})
    print(f"prompt_n={t.get('prompt_n')} reused={t.get('prompt_reused')} prompt_ms={t.get('prompt_ms', 0):.0f}")
    return out['choices'][0]['message']


m1 = [{'role': 'system', 'content': SYSTEM}, {'role': 'user', 'content': 'Explain what a hash map is in two sentences.'}]
a1 = chat(m1)
m2 = m1 + [{'role': 'assistant', 'content': a1.get('content') or '',
            **({'reasoning_content': a1['reasoning_content']} if a1.get('reasoning_content') else {})},
           {'role': 'user', 'content': 'And a binary heap?'}]
chat(m2)
chat([{'role': 'system', 'content': SYSTEM}, {'role': 'user', 'content': 'What is a mutex? One sentence.'}])
