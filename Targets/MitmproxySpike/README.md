# mitmproxy integration spike

This is a runnable experiment, not a shipping proxy or Threading plugin. It leaves
`threading-proxyd`, the existing `traffic_*` tools, installation, certificate trust and
system proxy settings untouched.

Run it on macOS with the official arm64 `mitmdump` executable:

```sh
python3 scripts/test-mitmproxy-spike.py \
  --mitmdump /path/to/mitmproxy.app/Contents/MacOS/mitmdump
```

The harness creates a disposable P-256 CA and two distinct P-256 leaf certificates,
with a SEC1 PEM key for mitmproxy as Threading currently stages, an HTTPS
origin, a private Unix control socket and a loopback regular-mode proxy. It never
installs certificate trust. `threading_addon.py` asks its host over that socket in
`client_connected`, then streams both body directions through callbacks that retain
only the first 16 KiB. At most 64 captures can be active and 64 completed flow
events can wait for the host; full request and response bodies are not stored by
the addon. A queue overflow drops an observation without changing forwarding.

## Live result, 2026-11-17

The official mitmproxy 12.3.1 macOS arm64 archive was 55,867,766 bytes and matched
the SHA-256 published in the [Homebrew cask][cask]:
`9b7f7a8e3fd1b1544089c937c579ef1f0f503f0ea598c25bda9eab077c735b93`.
Its complete app bundle passed `codesign --verify --deep --strict` outside the
restricted command sandbox. The executable reports Python 3.15.1 and OpenSSL 4.0.3.
The current managed-plugin archive ceiling is 100 MiB, so this upstream archive
fits that *size* gate; a Threading-signed and notarized package has not been built.

The live harness passed these checks:

- A CONNECT sent immediately after TCP accept produced no CONNECT hook event,
  response or upstream request while client approval was pending. Denial closed
  it without reaching the origin.
- Approval permitted a second connection. Mitmproxy presented the supplied
  exact-host leaf, verified the origin against the explicit test CA and forwarded
  a 312,000-byte request and 336,000-byte response unchanged.
- The host received only 16 KiB body prefixes, with exact total byte counts and
  truncation flags. An unselected HTTPS port was an opaque tunnel whose peer
  certificate remained the origin's certificate.
- Mitmproxy's generated CA material stayed in the disposable `confdir`. The
  selected connection used the supplied leaf, not that generated CA.

The addon uses documented [connection hooks][hooks], [custom leaf certificates][certs],
[stream callbacks][stream] and [exact host selection][hosts].

## Still to prove before replacement

- Supply leaves from Threading's **non-exportable Keychain CA** through the real
  `ProxyCertificateAuthority` path. The spike matched its key algorithm and PEM
  format but used OpenSSL-generated test keys.
- Move approval and observation messages onto a versioned, bounded host IPC
  contract. Test concurrent clients, expiry, reconnects, process death and the
  existing saved-IP grant semantics. This spike asks once per connection.
- Preserve the `traffic_*` response shapes, redaction, flow history, mock
  fixtures and release-on-session-end behavior. This spike emits only private
  summaries and has no agent-facing control route.
- Package a pinned mitmdump runtime in the existing managed plugin pipeline,
  verify its nested code and notarization, and test update/rollback. The official
  binary is signed by mitmproxy's team; the current proxy helper verifier requires
  Threading's team.
- Measure sustained throughput, memory and flow loss with the repository's
  scaling fixture. The live proof covers one large exchange, not a load claim.

[cask]: https://github.com/Homebrew/homebrew-cask/blob/main/Casks/m/mitmproxy.rb
[hooks]: https://docs.mitmproxy.org/stable/api/events.html
[certs]: https://docs.mitmproxy.org/stable/concepts/certificates/
[stream]: https://docs.mitmproxy.org/stable/api/mitmproxy/http.html
[hosts]: https://docs.mitmproxy.org/stable/howto/ignore-domains/
