// Keep the mini-app on its registered origin. Only public Pages assets are
// proxied. Never forward cookies, wallet state, or authorization headers.
const bootstrap = `<script data-cfasync="false">
(function(){
  function native(){return !!(window.nimiq || window.nimiqPay || window.flutter_inappwebview || /Nimiq[ -]?Pay/i.test(navigator.userAgent));}
  const embedded = /; wv\\)|\\bwv\\b|iPhone|iPad|Android/i.test(navigator.userAgent);
  if (!native()) {
    setTimeout(function(){
      if (native() || window._nimiqReady) return;
      if (/\\bwv\\b/i.test(navigator.userAgent) || (/iPhone|iPad/i.test(navigator.userAgent) && !/Safari\\//.test(navigator.userAgent))) return;
      location.replace("https://nimjump.nimiqbase.com" + location.pathname + location.search + location.hash);
    }, embedded ? 4000 : 1200);
  }
})();
</script>`;
addEventListener('fetch', event => event.respondWith(serve(event.request)));
async function serve(request) {
  const url = new URL(request.url);
  if (url.hostname !== 'nimjump.zetashare.com') return new Response(null,{status:404});
  if (!['GET','HEAD'].includes(request.method)) return new Response(null,{status:405});
  url.hostname = 'nimjump.pages.dev';
  url.protocol = 'https:';
  url.port = '';
  url.search = '';
  const headers = new Headers();
  for (const key of ['Range','If-Range','Accept']) if (request.headers.has(key)) headers.set(key, request.headers.get(key));
  const result = await fetch(url.toString(), {method:request.method,headers,redirect:'manual'});
  const out = new Response(result.body,result);
  out.headers.delete('set-cookie');
  out.headers.set('X-NimJump-Origin','legacy');
  if (out.headers.has('location')) {
    const target = new URL(out.headers.get('location'),url);
    if (target.host !== url.host) return new Response(null,{status:502});
    out.headers.set('location',target.pathname + new URL(request.url).search);
  }
  if (!(out.headers.get('content-type')||'').includes('text/html')) return out;
  out.headers.set('Cache-Control','no-store');
  out.headers.delete('etag');
  if (request.method==='HEAD') return out;
  return new HTMLRewriter().on('head',{element(e){e.prepend(bootstrap,{html:true});}}).transform(out);
}
