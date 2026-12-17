# Configuration Guide

This guide covers all configuration options for the Magento FrankenPHP Docker images.

## Environment Variables

### Core Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `SERVER_NAME` | `localhost` | Domain name for the server |
| `USER_ID` | `1000` | UID for www-data user (dev) |
| `GROUP_ID` | `1000` | GID for www-data user (dev) |
| `MAGENTO_RUN_MODE` | `developer` | Magento run mode |

### SSL Variables (Dev)

| Variable | Default | Description |
|----------|---------|-------------|
| `ENABLE_SSL_DEV` | `true` | Generate a locally-trusted certificate with mkcert at startup |
| `CADDY_TLS_CONFIG` | (empty, auto) | Set explicitly to skip mkcert and use `internal` or your own `cert key` paths |
| `CAROOT` | (mkcert default) | Path to a shared mkcert CA so generated certs are trusted by the host |

### Caddy Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `CADDY_GLOBAL_OPTIONS` | (empty) | Global Caddy options |
| `FRANKENPHP_CONFIG` | (empty) | FrankenPHP-specific config |
| `CADDY_EXTRA_CONFIG` | (empty) | Additional config blocks |
| `CADDY_SERVER_EXTRA_DIRECTIVES` | (empty) | Extra server directives |

## PHP Extensions

All Magento-required extensions are pre-installed:

```
bcmath, gd, intl, mbstring, opcache, pdo_mysql, soap, xsl, zip, sockets, ftp, sodium, redis, apcu
```

## PHP Configuration

### OPcache (Production)

```ini
opcache.enable=1
opcache.memory_consumption=512
opcache.max_accelerated_files=130986
opcache.validate_timestamps=0
```

### Xdebug (Development)

The dev image includes Xdebug with configurable settings via environment variables:

| Variable | Default | Description |
|----------|---------|-------------|
| `XDEBUG_MODE` | `debug` | Xdebug mode (debug, coverage, develop, profile, trace, off) |
| `XDEBUG_CLIENT_HOST` | `host.docker.internal` | IDE host address |
| `XDEBUG_CLIENT_PORT` | `9003` | IDE listening port |
| `XDEBUG_START_WITH_REQUEST` | `trigger` | When to start debugging (trigger, yes, no) |
| `XDEBUG_IDEKEY` | `PHPSTORM` | IDE key for session identification |

Example configuration:

```yaml
services:
  app:
    image: mohelmrabet/magento-frankenphp:dev
    environment:
      XDEBUG_MODE: debug
      XDEBUG_CLIENT_HOST: host.docker.internal
      XDEBUG_CLIENT_PORT: 9003
      XDEBUG_START_WITH_REQUEST: trigger
      XDEBUG_IDEKEY: PHPSTORM
```

**Triggering Xdebug:**
- Add `?XDEBUG_SESSION=PHPSTORM` to URL
- Use browser extension (Xdebug Helper)

For detailed Xdebug configuration including IDE setup, CLI debugging, and troubleshooting, see the [Xdebug Configuration Guide](xdebug.md).

## SSL Certificates

### Development (mkcert)

On startup, the dev image generates a TLS certificate for `SERVER_NAME` using
[mkcert](https://github.com/FiloSottile/mkcert), stored in the `/data/caddy/mkcert`
volume. By default this uses a CA generated inside the container, which your
host browser won't trust yet — you'll see a warning once, and can inspect/accept
it manually.

**Option 1: Accept browser warning**

Click "Advanced" → "Proceed to site" in browser.

**Option 2: Trust the certificate automatically**

Share your host's mkcert CA with the container:

```bash
./bin/setup-ssl
```

This installs mkcert's CA in your host trust stores and prints the
`docker-compose.yml` volume/env snippet to mount that CA into the container
(`CAROOT`), so the container signs its certificate with the same CA the host
already trusts. Restart the container afterwards.

**Option 3: Fall back to Caddy's internal self-signed TLS**

```yaml
environment:
  ENABLE_SSL_DEV: "false"
```

or set `CADDY_TLS_CONFIG: internal` to skip mkcert explicitly.

### Production (Let's Encrypt)

Caddy handles SSL automatically:

```yaml
environment:
  SERVER_NAME: yourdomain.com www.yourdomain.com
```

## Security

The Caddyfile includes these security features:

- ✅ Blocked: `.git`, `.env`, `.htaccess`, `.htpasswd`
- ✅ Directory traversal protection
- ✅ XML files in `/errors/` blocked
- ✅ Customer/downloadable media protected
- ✅ X-Frame-Options headers
- ✅ Automatic HTTPS

## Performance Tuning

### Docker Resources

Recommended minimums:
- **Memory**: 8GB
- **CPUs**: 4

### Set a container memory limit

Give the `app` container an explicit memory limit, in production as well as in
development. Since FrankenPHP 1.14.1 ([php/frankenphp#2878](https://github.com/php/frankenphp/pull/2878)),
FrankenPHP reads the limit of the container (its cgroup) instead of the memory
of the host:

- The Go runtime of FrankenPHP sets its own memory limit to 90% of the
  container limit, so its garbage collector works harder before the kernel
  kills the container.
- `max_threads auto` computes its thread limit from this memory:
  `(90% of the container limit) / memory_limit`. Without a container limit,
  FrankenPHP uses the memory of the whole host, and a small container on a big
  host can start enough PHP threads to be killed under load.

```yaml
# compose.yaml
services:
  app:
    image: mohelmrabet/magento-frankenphp:php8.4-fp1.14.2-base
    mem_limit: 8g          # hard limit of the container
    mem_reservation: 6g    # optional: soft limit
    environment:
      # optional: let FrankenPHP add PHP threads on demand, up to the memory limit
      FRANKENPHP_CONFIG: "max_threads auto"
```

With Docker Swarm, set the same limit under `deploy.resources.limits.memory`.
On a platform that does not expose a cgroup limit, set `GOMEMLIMIT` (for
example `GOMEMLIMIT=7GiB`) to give FrankenPHP the same information.

The images set `memory_limit = 2G` (`common/conf/app.ini`). With an 8 GB
container limit, `max_threads auto` therefore allows only about 3 threads, which
can be fewer than you need. `auto` never goes below the threads started at
boot. If you need more threads, either lower `memory_limit` for web requests,
raise the container limit, or set an explicit number, for example
`FRANKENPHP_CONFIG: "max_threads 16"`, and keep
`max_threads × memory_limit` below the container limit.

### macOS/Windows File Sync

For better performance:

```yaml
# docker-compose.override.yml
services:
  app:
    volumes:
      - type: bind
        source: ./src
        target: /var/www/html
        consistency: cached
```

## FrankenPHP behaviour changes

### Incomplete request bodies return 400 or 408 (FrankenPHP 1.14.2+)

The `fp1.14.2` images and later include
[php/frankenphp#2872](https://github.com/php/frankenphp/pull/2872). Before this
change, when a request body was cut (the client closed the connection early,
the body was shorter than its `Content-Length`, a chunked body had no last
chunk, an HTTP/2 or HTTP/3 stream was reset, or the body stalled past the read
timeout), PHP received the bytes that had arrived as if they were the complete
body, and Magento processed the truncated form or payload.

FrankenPHP now rejects these requests:

| Situation | Response | Magento code |
|-----------|----------|--------------|
| Body cut or shorter than `Content-Length` | `400 Bad Request` | Does not run for POST and multipart forms |
| Body stalls longer than `request_body_timeout` (default 60s) | `408 Request Timeout` | Does not run for POST and multipart forms |
| Script reads `php://input` itself (for example a REST `PUT` body) | `400` or `408` | `FrankenPHP\RequestBodyIncompleteException` is thrown at the read |
| Body too large | `413` (no change) | Does not run |

What this means for a Magento store:

- **Data safety improves.** A truncated checkout, admin form or REST payload is
  no longer saved with cut values.
- **More 4xx in logs and metrics.** Clients that disconnect during an upload now
  show up as `400` (or `408`) in the access log instead of `200`. A client that
  has already closed the connection never receives this response.
- **Slow uploads.** A client that pauses for more than 60s while sending a body
  now gets a `408`. A steady upload of any size is not affected. The timeout
  is an option of the `php_server` directive, so changing it needs a custom
  Caddyfile (see [Caddyfile Configuration](Caddyfile.md)):

  ```caddyfile
  php_server {
      request_body_timeout 120s
  }
  ```
- **Error logs.** If the exception reaches Magento's error handler (REST or
  GraphQL code that reads the raw body), it is reported as
  `Request body incomplete`. The client still gets FrankenPHP's 400/408, not a
  500. Custom code can catch `FrankenPHP\RequestBodyException`, the parent of
  both `RequestBodyIncompleteException` and `RequestBodyTooLargeException`.
- Behind a reverse proxy that buffers the whole body (Varnish, nginx), the
  proxy usually handles truncated bodies first, so FrankenPHP rarely sees them.

See [Incomplete request bodies](https://frankenphp.dev/docs/config/#incomplete-request-bodies)
in the FrankenPHP documentation.

## Troubleshooting

### Permission Issues

```bash
docker compose exec app chown -R www-data:www-data var generated pub
```

### Container Won't Start

```bash
docker compose logs app
docker compose exec app caddy validate --config /etc/caddy/Caddyfile
```

## See Also

- [Xdebug Configuration](xdebug.md)
- [Caddyfile Configuration](Caddyfile.md)
- [Getting Started](getting-started.md)
