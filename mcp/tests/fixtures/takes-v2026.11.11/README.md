# A real Takes project for future upgrade tests

The last upgrade check had no project known to come from an earlier release. This sample was saved by Takes v2026.11.11, not written by hand. Reopening a copy in that same version recovered **Blue Square** and its exact script. No newer version was tested.

[Takes v2026.11.11](https://github.com/marvtub/takes-public/releases/tag/v2026.11.11), public commit `737137fb53a361bf78c5761bee747cf69ee48038`. The shipped MCP server (`mcp/takes_mcp.py`, Git blob `96e27cccdb8449077879bcaf2c27ff4bd15a9dec`) writes the same project format as the Mac app.

Capture command: `TAKES_ROOT=. TAKES_PYC_DIR=off TZ=UTC python3 -I -B "$RELEASE_SOURCE/mcp/takes_mcp.py"`, run from an empty scratch library with an empty home and outbound network blocked. Sent these standard JSON-RPC calls on stdin:

```jsonl
{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"create_project","arguments":{"name":"Synthetic Project"}}}
{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"create_session","arguments":{"project":"Synthetic Project","title":"Blue Square","script":"A blue square sits beside a red circle.\n","author":"fixture","open":false}}}
```

From a read-only copy of the library, run the same command with this line on stdin:

```jsonl
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_session","arguments":{"session":"Synthetic Project/2026-11-19-blue-square"}}}
```

Expected: title `Blue Square`, script `A blue square sits beside a red circle.` plus its newline, zero takes. Use a copy for future tests so the four original files stay byte for byte. The date and synthetic ID would change if recaptured.

SHA-256 for the writer output (from this directory):

```text
890eadbccc077cb03cabc2f785fbd98de1958051b3c7e9d686b3d4f82b3e557d  ./Synthetic Project/2026-11-19-blue-square/SESSION.md
d8ff50d793071bb0170e8acf3486295aae8fe499e8cdb5f9fe43741d4931734e  ./Synthetic Project/2026-11-19-blue-square/history/20261119-212409-main.md
3994840c4e9daf87190ce99f35fd31889818c434d25d0ae05308ad4f74225764  ./Synthetic Project/2026-11-19-blue-square/script.md
b3325de8e2ba5fa576d0a5b9a382380fad361a7193b7d0240e5949c656de0126  ./Synthetic Project/2026-11-19-blue-square/session.json
```
