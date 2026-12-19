'use strict';
// 加密信封：每个 WebSocket 文本帧 = base64( nonce(12) | ciphertext | tag(16) )
// 算法 AES-256-GCM，附加数据 AAD = "orbit-v1"。明文是 JSON：{ ts: 毫秒时间戳, msg: {...} }
// 服务器拒绝时间差超过 5 分钟或 nonce 重复的帧，用来防重放。
const crypto = require('crypto');

const AAD = Buffer.from('orbit-v1');
const MAX_SKEW_MS = 5 * 60 * 1000;

function seal(key, msg) {
  const nonce = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv('aes-256-gcm', key, nonce);
  cipher.setAAD(AAD);
  const plain = Buffer.from(JSON.stringify({ ts: Date.now(), msg }), 'utf8');
  const ct = Buffer.concat([cipher.update(plain), cipher.final()]);
  const tag = cipher.getAuthTag();
  return Buffer.concat([nonce, ct, tag]).toString('base64');
}

class Opener {
  constructor(key) {
    this.key = key;
    this.seen = new Map(); // nonce(hex) -> expiry
  }
  open(frame) {
    const buf = Buffer.from(String(frame), 'base64');
    if (buf.length < 12 + 16 + 2) throw new Error('frame too short');
    const nonce = buf.subarray(0, 12);
    const tag = buf.subarray(buf.length - 16);
    const ct = buf.subarray(12, buf.length - 16);
    const decipher = crypto.createDecipheriv('aes-256-gcm', this.key, nonce);
    decipher.setAAD(AAD);
    decipher.setAuthTag(tag);
    const plain = Buffer.concat([decipher.update(ct), decipher.final()]);
    const obj = JSON.parse(plain.toString('utf8'));
    const now = Date.now();
    if (typeof obj.ts !== 'number' || Math.abs(now - obj.ts) > MAX_SKEW_MS) {
      throw new Error('timestamp out of window');
    }
    const id = nonce.toString('hex');
    this._gc(now);
    if (this.seen.has(id)) throw new Error('replayed frame');
    this.seen.set(id, now + 2 * MAX_SKEW_MS);
    return obj.msg;
  }
  _gc(now) {
    if (this.seen.size < 4096) return;
    for (const [k, exp] of this.seen) if (exp < now) this.seen.delete(k);
  }
}

function b64url(buf) {
  return buf.toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}
function fromB64url(s) {
  s = s.replace(/-/g, '+').replace(/_/g, '/');
  while (s.length % 4) s += '=';
  return Buffer.from(s, 'base64');
}

module.exports = { seal, Opener, b64url, fromB64url };
