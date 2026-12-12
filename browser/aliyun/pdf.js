async ({page, url, limit}) => {
  if (location.href !== page) return null;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 12000);
  try {
    const r = await fetch(url, {
      credentials: "same-origin", redirect: "error", referrerPolicy: "no-referrer",
      signal: controller.signal,
    });
    if (!r.ok || !r.body || Number(r.headers.get("content-length")) > limit) return null;
    const reader = r.body.getReader();
    const parts = [];
    let size = 0;
    while (true) {
      const {done, value} = await reader.read();
      if (done) break;
      size += value.length;
      if (size > limit) { await reader.cancel(); return null; }
      for (let i = 0; i < value.length; i += 16384) {
        parts.push(String.fromCharCode(...value.subarray(i, i + 16384)));
      }
    }
    const bytes = parts.join("");
    return bytes.startsWith("%PDF-") || bytes.startsWith("PK\x03\x04") ? btoa(bytes) : null;
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
    controller.abort();
  }
}
