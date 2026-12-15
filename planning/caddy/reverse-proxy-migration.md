# Reverse Proxy Migration

## TOC

- [Purpose](#purpose)
- [What Changes](#what-changes)
- [What We Verified](#what-we-verified)
- [The Plan](#the-plan)
- [Open Questions](#open-questions)

## Purpose

The purpose of this document is to record what swapping the reverse proxy from
nginx to Caddy involves for this repo, so the change is made deliberately
instead of discovered.

This matters because the two proxies differ in one way that no configuration
review would catch: Caddy does not compress a response unless it is asked to,
and the ZK theme is four and a half megabytes uncompressed.

## What Changes

The new module does the same job as the one it replaces — terminate TLS on 80
and 443, and proxy to Jetty on 127.0.0.1:8443 — and the swap touches three
places:

| What | What happens |
|---|---|
| The proxy module | `idempiere-nginx.nix` gives way to `idempiere-caddy.nix` |
| The install step | `install.sh` names the module it wires into `configuration.nix` |
| The path-prefix feature | Dropped — see [Open Questions](#open-questions) |

The certificate stays self-signed, and Caddy serves it directly. Caddy
redirects HTTP to HTTPS on its own, so the redirect nginx spelled out is not
needed.

> 💡 **Tip** - The Caddyfile is inline in the module rather than a file beside
> it. Every path that installs a payload pushes `*.nix` only, so a separate
> file would have to be taught to each of them.

## What We Verified

These were measured on a running instance, against the same application tree,
with a browser and with `curl`.

### Compression is opt-in

Caddy's [`encode` directive](https://caddyserver.com/docs/caddyfile/directives/encode)
is not in its default handler chain. Without it, the same response arrives
uncompressed:

| Proxy | login page | theme stylesheet |
|---|---|---|
| nginx (`gzip on`) | 1.4 KB, gzip | 19 KB, gzip |
| Caddy, no `encode` | 3.8 KB, uncompressed | 106 KB, uncompressed |
| Caddy, `encode gzip zstd` | 1.4 KB, gzip | 20 KB, gzip |

The whole ZK theme is about 4.9 MB uncompressed, so this is the difference
between a page that arrives and a page that does not.

### The upstream transport directive changed

Caddy 2.10 renamed `transport tls` to `transport http`, and the skip-verify
option moved inside it:

```
reverse_proxy https://127.0.0.1:8443 {
    transport http {
        tls_insecure_skip_verify
    }
}
```

`transport tls` fails to adapt with `module not registered:
http.reverse_proxy.transport.tls`.

### The admin API has to stay on

The NixOS module reloads Caddy when its configuration changes, and `caddy
reload` uses the admin API. Turning the admin API off breaks that path, so
the module leaves it at Caddy's default — `localhost:2019`, not reachable from
outside.

### The swap is not faster

Five browser runs each, same backend, same data:

| Proxy | median login form visible | bytes |
|---|---|---|
| nginx | 1620 ms | 85–131 KB |
| Caddy | 1558 ms | 131–178 KB |

The difference is noise. The case for the swap is a smaller and simpler
program, not speed.

### The server push is unaffected

The browser's WebSocket upgrade reaches Jetty through Caddy exactly as it does
through nginx, and the long-poll the application actually uses — a POST to the
Atmosphere endpoint — is an ordinary request either way.

> 📝 **Note** - The application does not use WebSockets by default. The
> implementation is in the application tree but stays off unless a JVM
> property turns it on; see `idempiere-core` → `DelegatingServerPush`. The swap
> therefore cannot change how the server push behaves.

## The Plan

1. Add `idempiere-caddy.nix` at the repo root, and point `install.sh` at it.
2. Replace the nginx module in the install path.
3. Launch a factory instance and check: the login page, a login, a business
   window, a tab load, the REST API, and a server-push event.
4. Port the change to the production repo, where the module manifest names the
   file and the deploy script pushes it.

## Open Questions

- **The path-prefix feature.** The nginx module can rewrite responses so that
  an instance answers under a prefix such as `/id-04/`. Caddy has no
  equivalent without a plugin. The feature is unused — every module sets the
  prefix to empty — so the plan is to drop it. If an external load balancer
  relies on it, that changes the answer.
