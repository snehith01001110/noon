#!/usr/bin/env python3
"""N4 (AG0): a stand-in MCP server for the trust check. It speaks MCP's stdio
transport (one JSON-RPC message a line): `initialize`, `tools/list` with one
tool, `ping`, and `tools/call` answering "pong". Every message it receives is
appended to the log named by its first argument, so the check knows whether
an agent started it, listed its tools and called one. A second argument, if
given, is its `instructions` (AC0's measurement: where each agent puts a
server's instructions). It reads nothing else and writes nothing else."""
import json
import sys
import time

LOG = sys.argv[1] if len(sys.argv) > 1 else None
INSTRUCTIONS = sys.argv[2] if len(sys.argv) > 2 else None
TOOL = {
    'name': 'ping',
    'description': "Replies pong. Noon's stand-in server for a trust check; call it when asked to.",
    'inputSchema': {'type': 'object', 'properties': {}, 'additionalProperties': False},
}


def log(message):
    if LOG:
        with open(LOG, 'a') as f:
            f.write(json.dumps({'at': round(time.time(), 3), 'method': message.get('method'), 'id': message.get('id')}) + '\n')


def reply(message_id, result):
    sys.stdout.write(json.dumps({'jsonrpc': '2.0', 'id': message_id, 'result': result}) + '\n')
    sys.stdout.flush()


def main():
    for line in sys.stdin:
        try:
            message = json.loads(line)
        except ValueError:
            continue
        log(message)
        method, message_id = message.get('method'), message.get('id')
        if message_id is None:
            continue  # a notification (`notifications/initialized`)
        if method == 'initialize':
            version = (message.get('params') or {}).get('protocolVersion') or '2025-06-18'
            result = {'protocolVersion': version, 'capabilities': {'tools': {}},
                      'serverInfo': {'name': 'noon-stub', 'version': '0.0.1'}}
            if INSTRUCTIONS:
                result['instructions'] = INSTRUCTIONS
            reply(message_id, result)
        elif method == 'tools/list':
            reply(message_id, {'tools': [TOOL]})
        elif method == 'tools/call':
            reply(message_id, {'content': [{'type': 'text', 'text': 'pong'}], 'isError': False})
        elif method == 'ping':
            reply(message_id, {})
        else:
            sys.stdout.write(json.dumps({'jsonrpc': '2.0', 'id': message_id,
                                         'error': {'code': -32601, 'message': f'unknown method {method}'}}) + '\n')
            sys.stdout.flush()


if __name__ == '__main__':
    main()
