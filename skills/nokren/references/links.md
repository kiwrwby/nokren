# Links: `nokren link clean`

```
nokren link clean [--json] [--copy] [--except HOST,...] [--strip PARAM,...] [URL...]
```

Removes tracking parameters (`utm_*`, `fbclid`, `gclid`, YouTube `si`, …) and unwraps redirect links (Google `/url`, Facebook `l.php`, VK `away.php`, …). Offline: it never opens the link, so shorteners (`t.co`, `bit.ly`) are left as they are.

```bash
nokren link clean 'https://youtu.be/dQw4w9WgXcQ?si=abc&t=42&utm_source=x'
# → https://youtu.be/dQw4w9WgXcQ?t=42
nokren link clean --json 'https://youtu.be/dQw4w9WgXcQ?si=abc&t=42&utm_source=x' 'not a link'
# {"cleaned":"https://youtu.be/dQw4w9WgXcQ?t=42","original":"…","removed":[{"count":1,"name":"si","rule":"YouTube"},{"count":1,"name":"utm_source","rule":"Tracking"}],"status":"cleaned","unwrapped":[],"warnings":[]}
# {"cleaned":"not a link","original":"not a link","removed":[],"status":"invalid","unwrapped":[],"warnings":[]}
pbpaste | nokren link clean      # one link per line on stdin
```

- One output line per input, in order, so pipelines stay aligned. Invalid input is passed through unchanged.
- `status`: `cleaned` (something removed), `clean` (nothing to remove), `skipped` (left alone on purpose, see `warnings`), `invalid` (not a web link).
- Skipped on purpose: links with a user name or password, signed links (`X-Amz-*`, `sig`, `token`, `code`+`state`, …), because removing any parameter would break them.
- Navigation parameters (YouTube `v`, `t`, `list`; search `q`; …) and unknown parameters are kept.
- `--except example.com,…` leaves those hosts alone. `--strip name,campaign_*` also removes those parameters.
- `--copy` puts the cleaned links on the clipboard. Don't use it unless the user asks: it replaces whatever they copied.
- Exit 0 when every input was a web link, 1 when one wasn't, 2 on a usage error.
