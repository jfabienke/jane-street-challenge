# ProtoSeq video player

Share [HTTPS over 10BASE-T](https://protoseq.arqitekta.com/watch/ethernet) by email.
For a visual link, insert [the poster](https://protoseq.arqitekta.com/ethernet.jpg)
and link it to the player. The page and video are public. The `noindex` header
asks search engines to omit them from results.

The `protoseq-watch` Cloudflare Worker serves the page from `public/` and
streams only `ethernet.mp4` from the private `protoseq-media` R2 bucket.
The [source movie](../../docs/architecture/protoseq-ethernet.mp4) comes from
the [Ethernet replay](../../sim/flythrough/README.md#ethernet). The poster
uses the same renderer with `--clean --still 2.45`. Chapter offsets follow
[`eth_scene.py`](../../sim/flythrough/eth_scene.py).

## Preview locally

Run these commands from `tools/protoseq-watch/` with Wrangler 4.

```sh
wrangler r2 object put protoseq-media/ethernet.mp4 --local \
  --file ../../docs/architecture/protoseq-ethernet.mp4 --content-type video/mp4
wrangler dev --local-protocol https
```

## Update the public player

Use the authenticated Cloudflare account that owns the zone and bucket.
Only repeat the upload when replacing the film. Browsers can cache it for an hour.

```sh
wrangler r2 object put protoseq-media/ethernet.mp4 --remote \
  --file ../../docs/architecture/protoseq-ethernet.mp4 \
  --content-type video/mp4 --content-disposition inline
wrangler deploy
```

Confirm the page opens without signing in and each chapter starts playback.
The range request should return HTTP 206 and the two hashes should match.

```sh
video=https://protoseq.arqitekta.com/ethernet.mp4
curl -fsS -D - -o /dev/null -r 0-1 "$video"
curl -fsS "$video" | shasum -a 256
shasum -a 256 ../../docs/architecture/protoseq-ethernet.mp4
```
