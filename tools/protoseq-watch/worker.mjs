// Cloudflare serves the player and poster as static assets. Only this object
// in the private bucket is public, even if other files are uploaded later.
const video = "ethernet.mp4";

export default {
  async fetch(request, { MEDIA, ASSETS }) {
    const url = new URL(request.url);
    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response(null, { status: 405, headers: { Allow: "GET, HEAD" } });
    }
    if (url.pathname === "/" || url.protocol === "http:") {
      if (url.pathname === "/") url.pathname = "/watch/ethernet";
      url.protocol = "https:";
      return Response.redirect(url, 302);
    }
    if (url.pathname !== "/" + video) return ASSETS.fetch(request);

    // Let R2 serve byte ranges without buffering the movie in the Worker.
    const head = request.method === "HEAD";
    const range = request.headers.get("Range");
    const validator = request.headers.get("If-Range");
    const partial = !head && /^bytes=(?:\d+-\d*|-\d+)$/i.test(range)
      && (!validator || validator === (await MEDIA.head(video))?.httpEtag);
    let file;
    try {
      file = head ? await MEDIA.head(video)
        : await MEDIA.get(video, partial ? { range: request.headers } : {});
    } catch (error) {
      if (!partial || !error.message.endsWith("(10039)")) throw error;
      const meta = await MEDIA.head(video);
      if (!meta) return new Response(null, { status: 404 });
      return new Response(null, {
        status: 416, headers: { "Content-Range": "bytes */" + meta.size },
      });
    }
    if (!file) return new Response(null, { status: 404 });
    const headers = new Headers({
      "Content-Type": "video/mp4",
      "Content-Disposition": "inline",
      "Content-Length": file.size,
      "Accept-Ranges": "bytes",
      "Cache-Control": "public, max-age=3600",
      "X-Content-Type-Options": "nosniff",
      "X-Robots-Tag": "noindex",
      "ETag": file.httpEtag,
    });
    if (request.headers.get("If-None-Match") === file.httpEtag) {
      headers.delete("Content-Length");
      return new Response(null, { status: 304, headers });
    }
    if (partial && file.range) {
      const { offset, length } = file.range;
      headers.set("Content-Length", length);
      headers.set("Content-Range", `bytes ${offset}-${offset + length - 1}/${file.size}`);
      return new Response(file.body, { status: 206, headers });
    }
    return new Response(head ? null : file.body, { headers });
  },
};
