import { DurableObject } from "cloudflare:workers";

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const headers = {"Cache-Control":"private, no-store", "X-Content-Type-Options":"nosniff"};
const status = code => new Response(null,{status:code,headers});
const label = s => typeof s === "string" && s.trim().length > 0 &&
    [...s].length <= 64 && !/[\x00-\x1f\x7f]/.test(s);
const sizeLimit = 64*1024*1024;

export default {
    async fetch(req,env) {
        const auth = req.headers.get("Authorization") || "";
        if (!/^Bearer [!-~]{32,256}$/.test(auth) || !env.SOUND_ACCOUNTS) return status(401);
        const hash = await crypto.subtle.digest("SHA-256",new TextEncoder().encode(auth.slice(7)));
        const key = Array.from(new Uint8Array(hash),x => x.toString(16).padStart(2,"0")).join("");
        const owner = JSON.parse(env.SOUND_ACCOUNTS)[key];
        if (!owner || !/^[a-zA-Z0-9_-]{1,64}$/.test(owner)) return status(401);
        const route = new URL(req.url).pathname;
        if (route !== "/v1/sounds" && !(route.startsWith("/v1/sounds/") && uuid.test(route.slice(11)))) return status(404);
        const internal = new Request(req);
        internal.headers.delete("Authorization");
        internal.headers.set("X-Owner",owner);
        try {
            return await env.LIBRARY.get(env.LIBRARY.idFromName(owner)).fetch(internal);
        } catch { return status(503); }
    }
};

// One coordinator per account. Audio lives only in the private bucket.
export class Library extends DurableObject {
    constructor(ctx,env) {
        super(ctx,env);
        this.inFlight = new Set();
        this.db = ctx.storage.sql;
        this.db.exec("CREATE TABLE IF NOT EXISTS sounds(id TEXT PRIMARY KEY, digest TEXT UNIQUE, meta TEXT, bytes INTEGER)");
        this.db.exec("CREATE TABLE IF NOT EXISTS uploads(op TEXT PRIMARY KEY, sound TEXT)");
        this.db.exec("CREATE INDEX IF NOT EXISTS by_sound ON uploads(sound)");
        this.db.exec("CREATE TABLE IF NOT EXISTS staging(path TEXT PRIMARY KEY)");
    }
    async alarm() {
        for (const {path} of this.db.exec("SELECT path FROM staging").toArray()) {
            if (this.inFlight.has(path)) continue;
            await this.env.AUDIO.delete(path);
            this.db.exec("DELETE FROM staging WHERE path=?",path);
        }
        if (this.inFlight.size) await this.ctx.storage.setAlarm(Date.now()+120000);
    }
    async fetch(req) {
        const owner = req.headers.get("X-Owner");
        const id = new URL(req.url).pathname.slice(11);
        const method = req.method;
        const length = Number(req.headers.get("Content-Length"));
        const pending = (req.headers.get("X-Pending-Uploads") || "").split(",").filter(Boolean);
        if (pending.length>64 || !pending.every(k=>uuid.test(k))) return status(400);
        let fields;
        if (method !== "GET") {
            if (!Number.isInteger(length) || length<1 || length>(method==="POST"?sizeLimit:262144)) return status(413);
            try {
                fields = method==="POST" ? JSON.parse(new TextDecoder("utf-8",{fatal:true}).decode(
                    Uint8Array.from(atob(req.headers.get("X-Audio-Meta")),c=>c.charCodeAt(0)))) : await req.json();
                if (!fields || typeof fields !== "object") return status(400);
            } catch { return status(400); }
        }
        // Do not hold an account lock while the Mac is uploading. A large request can exceed
        // the Durable Object lock deadline and can block the body stream itself.
        const key = crypto.randomUUID();
        if (method === "POST" && !id) {
            if (typeof fields.digest!=="string" || !/^[0-9a-f]{64}$/.test(fields.digest) ||
                typeof fields.operation!=="string" || !uuid.test(fields.operation)) return status(400);
            if (this.db.exec("SELECT op FROM uploads WHERE op=? AND sound IS NULL",fields.operation).toArray().length) return status(410);
            const path = owner+"/"+key;
            await this.ctx.storage.setAlarm(Date.now()+15*60000);
            this.db.exec("INSERT INTO staging VALUES(?)",path);
            this.inFlight.add(path);
            try { await this.env.AUDIO.put(path,req.body,{sha256:fields.digest}); }
            catch { this.inFlight.delete(path); return status(503); }
        }
        const result = await this.ctx.blockConcurrencyWhile(async()=>{
            const db = this.db;
            const byID = k => db.exec("SELECT meta FROM sounds WHERE id=?",k).toArray()[0];
            const receipt = k => db.exec("SELECT sound FROM uploads WHERE op=?",k).toArray()[0];
            const path = k => owner + "/" + k;
            if (method === "GET" && id) {
                if (!byID(id)) return status(404);
                const obj = await this.env.AUDIO.get(path(id));
                if (!obj) return status(404);
                return new Response(obj.body,{headers:{...headers,"Content-Type":"application/octet-stream","Content-Length":String(obj.size)}});
            } else if (method === "POST" && !id) {
                const {operation,name,kind,style,ext,digest,signature,seconds,original} = fields;
                if (!uuid.test(operation) || !label(name) || !label(style) || !["music","effect"].includes(kind) ||
                    !["mp3","m4a","wav","caf","aif","aiff"].includes(ext) || !/^[0-9a-f]{64}$/.test(digest) ||
                    !/^[0-9a-f]{32}$/.test(signature) || !Number.isFinite(seconds) || seconds<=0 || seconds>600 ||
                    typeof original!=="boolean") return status(400);
                const prior = receipt(operation);
                if (prior && !prior.sound) return status(410);
                const same = db.exec("SELECT id,meta FROM sounds WHERE digest=?",digest).toArray()[0];
                if ((prior && prior.sound!==same?.id) || (same && JSON.parse(same.meta).kind!==kind)) return status(409);
                if (!same) {
                    const {n,bytes} = db.exec("SELECT count(*) AS n, sum(bytes) AS bytes FROM sounds").one();
                    if (n>=5000 || bytes+length>4*1024**3) return status(507);
                }
                if (same) await this.env.AUDIO.delete(path(key));
                this.ctx.storage.transactionSync(()=>{
                    if (!same) db.exec("INSERT INTO sounds VALUES(?,?,?,?)",key,digest,JSON.stringify({
                        id:key,name:name.trim(),style:style.trim(),kind,seconds,ext,digest,signature,
                        original:Number(original),favorite:0,used:0}),length);
                    if (!prior) db.exec("INSERT INTO uploads VALUES(?,?)",operation,same?.id || key);
                    db.exec("DELETE FROM staging WHERE path=?",path(key));
                });
            } else if (method==="PATCH" && id) {
                const current = byID(id);
                if (!current) return status(404);
                const row = JSON.parse(current.meta);
                if (Object.keys(fields).length!==1) return status(400);
                if (label(fields.name)) row.name=fields.name.trim();
                else if (typeof fields.favorite==="boolean") row.favorite=Number(fields.favorite);
                else if (fields.used===true) row.used=Date.now();
                else return status(400);
                db.exec("UPDATE sounds SET meta=? WHERE id=?",JSON.stringify(row),id);
            } else if (method==="DELETE" && !id) {
                if (!Array.isArray(fields.ids) || !fields.ids.length || fields.ids.length>5000 ||
                    !fields.ids.every(k=>typeof k==="string" && uuid.test(k))) return status(400);
                const keys=[...new Set(fields.ids)];
                // Invalidate all old receipts before cleaning up the objects. Interrupted deletes are retried by alarm.
                await this.ctx.storage.setAlarm(Date.now()+120000);
                this.ctx.storage.transactionSync(()=>{
                    for (const key of keys) {
                        if (!byID(key)) continue;
                        db.exec("INSERT OR IGNORE INTO staging VALUES(?)",path(key));
                        db.exec("UPDATE uploads SET sound=NULL WHERE sound=?",key);
                        db.exec("DELETE FROM sounds WHERE id=?",key);
                    }
                });
                for (let i=0;i<keys.length;i+=500) {
                    const group = keys.slice(i,i+500).map(path);
                    await this.env.AUDIO.delete(group);
                    for (const k of group) db.exec("DELETE FROM staging WHERE path=?",k);
                }
            } else if (method!=="GET") return status(405);
            const items=db.exec("SELECT meta FROM sounds ORDER BY rowid DESC").toArray().map(r=>JSON.parse(r.meta));
            const receipts={};
            for (const k of pending) {
                const prior=receipt(k);
                if (prior) receipts[k]=prior.sound || "";
            }
            return Response.json({account:owner,items,receipts},{headers});
        }).finally(()=>this.inFlight.delete(owner+"/"+key));
        if (method==="POST" && !id && !result.ok) {
            const path=owner+"/"+key;
            await this.env.AUDIO.delete(path);
            this.db.exec("DELETE FROM staging WHERE path=?",path);
        }
        return result;
    }
}
