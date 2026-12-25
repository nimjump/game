const vm = require('node:vm');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const sandbox = { addEventListener() {} };
vm.runInNewContext(fs.readFileSync(__dirname+'/worker.js','utf8'),sandbox);
const script = vm.runInNewContext('bootstrap',sandbox);
const html = process.argv[2] ? fs.readFileSync(process.argv[2],'utf8') : script;
assert(html.includes(script));
function route(userAgent, start, late) {
  let target, timeout;
  const window = {...start};
  vm.runInNewContext(script.slice(script.indexOf('>')+1,script.indexOf('</script>')),{
    window, navigator:{userAgent}, setTimeout(fn){timeout=fn;},
    location:{pathname:'/',search:'?ref=123',hash:'#anchor',replace(url){target=url;}}
  });
  Object.assign(window,late);
  if(timeout) timeout();
  return target;
}
for(const ua of ['Nimiq Pay','Android; wv)','iPhone AppleWebKit Mobile']) assert.equal(route(ua),undefined);
for(const key of ['nimiq','nimiqPay','flutter_inappwebview']) {
  assert.equal(route('Android',{[key]:{}}),undefined);
  assert.equal(route('Android',{}, {[key]:{}}),undefined);
}
for (const ua of ['Chrome','Android Chrome','iPhone Safari/605']) assert.equal(route(ua),'https://nimjump.nimiqbase.com/?ref=123#anchor');
console.log('Legacy routing OK');
