.accounts
| type == "array"
and all(.[];
  (.protocol == "ssh" or .protocol == "vmess" or .protocol == "vless" or .protocol == "trojan")
  and (.username | type == "string" and test("^[A-Za-z][A-Za-z0-9_-]{2,19}$"))
  and (.expires_at | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))
  and (if .protocol == "ssh" then true else
    (.credential | type == "string" and length >= 32)
    and (.ws_path | type == "string" and test("^/c/[a-f0-9]{48}$"))
    and (.xray_port | type == "number" and floor == . and . >= 11000 and . <= 11999)
    and (.proxy_port | type == "number" and floor == . and . >= 12000 and . <= 12999)
    and (.connection_limit | type == "number" and floor == . and . >= 1 and . <= 4096)
  end)
)
and ([.accounts[].username] | length == (unique | length))
and ([.accounts[] | select(.protocol != "ssh") | .xray_port] | length == (unique | length))
and ([.accounts[] | select(.protocol != "ssh") | .proxy_port] | length == (unique | length))
and ([.accounts[] | select(.protocol != "ssh") | .ws_path] | length == (unique | length))
