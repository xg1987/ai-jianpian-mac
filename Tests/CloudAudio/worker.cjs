// Offline integration test for the Worker, Durable Object SQLite and private R2 bucket.
// Use the Miniflare dependency of Wrangler 4. No deployed URL or account is used.
const { Miniflare } = require("miniflare");
const assert = require("node:assert/strict");
const { randomUUID, randomBytes, createHash } = require("node:crypto");
const { resolve } = require("node:path");
const digest = data => createHash("sha256").update(data).digest("hex");
const token = () => randomBytes(40).toString("hex");
const mac = token(), remote = token(), other = token();
const server = new Miniflare({
  cf: false, host: "127.0.0.1", modules: true, scriptPath: resolve(__dirname, "../../SoundCloudService/worker/index.js"),
  compatibilityDate: "2026-05-01", r2Buckets: ["AUDIO"],
  durableObjects: { LIBRARY: { className: "Library", useSQLite: true } },
  bindings: { SOUND_ACCOUNTS: JSON.stringify({[digest(mac)]:"a", [digest(remote)]:"a", [digest(other)]:"b"}) }
});
async function request(key, method = "GET", path = "", data, headers = {}, expected = 200) {
  const res = await fetch(new URL("/v1/sounds" + path,await server.ready), {
    method, headers: { Authorization: "Bearer " + key, ...headers }, body: data
  });
  assert.equal(res.status, expected, method + " " + path);
  if (!res.ok) return res.body?.cancel();
  if (method === "GET" && path) return Buffer.from(await res.arrayBuffer());
  return res.json();
}
async function run() {
  const bucket = await server.getR2Bucket("AUDIO");
  const bytes = Buffer.from("opaque storage test fixture");
  const meta = { kind: "effect", name: "测试", style: "提问", seconds: 1, ext: "wav",
    digest: digest(bytes), signature: "0".repeat(32), original: false, operation: randomUUID() };
  const send = (item, code) => request(mac, "POST", "", bytes,
    {"X-Audio-Meta": Buffer.from(JSON.stringify(item)).toString("base64")}, code);
  await request(token(), "GET", "", undefined, {}, 401);
  const alias = {...meta, operation:randomUUID()};
  const [one,two] = await Promise.all([send(meta),send(alias)]);
  assert.equal(one.items.length,1);
  const id = one.items[0].id;
  assert.equal(two.items[0].id,id);
  assert.equal((await request(other)).items.length,0);
  await request(other, "GET", "/" + id, undefined, {}, 404);
  assert.deepEqual(await request(remote,"GET","/"+id),bytes);
  await request(remote,"PATCH","/"+id,JSON.stringify({name:"改名"}));
  await request(remote,"PATCH","/"+id,JSON.stringify({favorite:true}));
  const [updated] = (await request(mac)).items;
  assert.equal(updated.name,"改名");
  assert.equal(updated.favorite,1);
  await send({...meta,kind:"music",operation:randomUUID()},409);
  assert.equal((await bucket.list()).objects.length,1);
  await request(mac,"DELETE","",JSON.stringify({ids:[id]}));
  await request(remote,"GET","/"+id,undefined,{},404);
  await send(meta,410);
  await send(alias,410);
  const operations = [meta.operation,alias.operation];
  const after = await request(remote,"GET","",undefined,{"X-Pending-Uploads":operations.join(",")});
  assert.deepEqual(after.receipts,Object.fromEntries(operations.map(op=>[op,""])));
  assert.equal(after.items.length,0);
  assert.equal((await bucket.list()).objects.length,0);
  console.log("PASS Worker authorization, simultaneous uploads, rename, favorite, removal, stale retries and R2 cleanup");
}
run().catch(err=>{ console.error(err);process.exitCode=1; }).finally(()=>server.dispose());
