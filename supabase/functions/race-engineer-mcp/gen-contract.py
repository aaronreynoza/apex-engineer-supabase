#!/usr/bin/env python3
"""Regenerate contract.ts (server instructions + tool definitions) from tools.md."""
import re, json
md = open('tools.md').read()
ins = re.search(r"## Server instructions.*?```text\n(.*?)```", md, re.S).group(1).strip()
tools = json.loads(re.search(r"```json\n(.*?)```", md, re.S).group(1))
open('contract.ts', 'w').write(
    "// GENERATED from tools.md (owner: dev-engineer). Regenerate with: python3 gen-contract.py\n"
    "export const INSTRUCTIONS = " + json.dumps(ins) + ";\n"
    "export const TOOL_DEFS: { name: string; sql: string; args: Record<string, string>; description: string; inputSchema: Record<string, unknown> }[] = "
    + json.dumps(tools, indent=1) + ";\n")
