# Caddy Reverse Proxy

The purpose of this directory is to hold the Caddy reverse-proxy work for this
repo before it lands: the module that would replace the nginx one, and the
note that records what we measured about it.

Nothing here is wired into an instance. The deployed proxy is still
`idempiere-nginx.nix`; when the change lands, the module moves to the repo
root and takes its place.

## Related Documentation

- [Reverse Proxy Migration](reverse-proxy-migration.md) — what changes, what we
  measured, and what is still open.
