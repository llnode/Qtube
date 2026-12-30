import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { base64UrlToBytes } from './QidCrypto';

const P_25519: bigint = (1n << 255n) - 19n;
const A24_25519: bigint = 121665n;
const textEncoder = new util.TextEncoder();
const textDecoder = util.TextDecoder.create('utf-8');

function modP(a: bigint): bigint {
  const r = a % P_25519;
  return r >= 0n ? r : r + P_25519;
}

function modPowP(base: bigint, exp: bigint): bigint {
  let res = 1n;
  let b = modP(base);
  let e = exp;
  while (e > 0n) {
    if ((e & 1n) === 1n) {
      res = (res * b) % P_25519;
    }
    b = (b * b) % P_25519;
    e >>= 1n;
  }
  return res;
}

function decodeLittleEndian32(bytes: Uint8Array): bigint {
  let n = 0n;
  for (let i = 31; i >= 0; i--) {
    n = (n << 8n) | BigInt(bytes[i]);
  }
  return n;
}

function encodeLittleEndian32(n: bigint): Uint8Array {
  const out = new Uint8Array(32);
  let v = modP(n);
  for (let i = 0; i < 32; i++) {
    out[i] = Number(v & 0xffn);
    v >>= 8n;
  }
  return out;
}

function concatUint8(a: Uint8Array, b: Uint8Array): Uint8Array {
  const out = new Uint8Array(a.length + b.length);
  out.set(a, 0);
  out.set(b, a.length);
  return out;
}

function assertSafeAadField(value: string, fieldName: string): void {
  if (!value || value.includes('|')) {
    throw new Error(`invalid_share_aad_${fieldName}`);
  }
  for (let i = 0; i < value.length; i++) {
    const code = value.charCodeAt(i);
    if (code <= 0x1F || code === 0x7F) {
      throw new Error(`invalid_share_aad_${fieldName}`);
    }
  }
}

function isAllZeroBytes(bytes: Uint8Array): boolean {
  let acc = 0;
  for (let i = 0; i < bytes.length; i++) {
    acc |= bytes[i];
  }
  return acc === 0;
}

/**
 * Pure RFC 7748 X25519 Montgomery ladder scalar multiplication (bit-exact with OpenSSL/Node crypto).
 */
export function x25519ScalarMult(scalar32: Uint8Array, uCoord32: Uint8Array): Uint8Array {
  if (scalar32.length !== 32 || uCoord32.length !== 32) {
    throw new Error('invalid_x25519_input_length');
  }
  const k = new Uint8Array(32);
  for (let i = 0; i < 32; i++) {
    k[i] = scalar32[i];
  }
  k[0] = k[0] & 248;
  k[31] = (k[31] & 127) | 64;

  const u = new Uint8Array(32);
  for (let i = 0; i < 32; i++) {
    u[i] = uCoord32[i];
  }
  u[31] = u[31] & 127;

  const kBig = decodeLittleEndian32(k);
  const x1 = modP(decodeLittleEndian32(u));

  let x2 = 1n;
  let z2 = 0n;
  let x3 = x1;
  let z3 = 1n;
  let swap = 0n;

  for (let t = 254n; t >= 0n; t--) {
    const kt = (kBig >> t) & 1n;
    swap ^= kt;
    if (swap === 1n) {
      const tmpX = x2;
      x2 = x3;
      x3 = tmpX;
      const tmpZ = z2;
      z2 = z3;
      z3 = tmpZ;
    }
    swap = kt;
    const A = modP(x2 + z2);
    const AA = modP(A * A);
    const B = modP(x2 - z2);
    const BB = modP(B * B);
    const E = modP(AA - BB);
    const C = modP(x3 + z3);
    const D = modP(x3 - z3);
    const DA = modP(D * A);
    const CB = modP(C * B);
    x3 = modP((DA + CB) * (DA + CB));
    z3 = modP(x1 * modP((DA - CB) * (DA - CB)));
    x2 = modP(AA * BB);
    z2 = modP(E * (AA + modP(A24_25519 * E)));
  }
  if (swap === 1n) {
    const tmpX = x2;
    x2 = x3;
    x3 = tmpX;
    const tmpZ = z2;
    z2 = z3;
    z3 = tmpZ;
  }
  return encodeLittleEndian32(modP(x2 * modPowP(z2, P_25519 - 2n)));
}

export function buildCloudShareEnvelopeAad(
  grantId: string,
  ownerUserId: string,
  granteeUserId: string,
  appSlug: string,
  granteeKeyVersion: number
): string {
  assertSafeAadField(grantId, 'grantId');
  assertSafeAadField(ownerUserId, 'ownerUserId');
  assertSafeAadField(granteeUserId, 'granteeUserId');
  assertSafeAadField(appSlug, 'appSlug');
  const kv = granteeKeyVersion >= 1 ? Math.floor(granteeKeyVersion) : 1;
  return `qcloud-share-v1|${grantId}|${ownerUserId}|${granteeUserId}|${appSlug}|kv${kv}`;
}

export interface OpenShareEnvelopeInput {
  grantId: string;
  ownerUserId: string;
  granteeUserId: string;
  appSlug: string;
  granteePrivateSeedB64Url: string;
  granteeKeyVersion: number;
  ephemeralPubB64Url: string;
  ivB64Url: string;
  tagB64Url: string;
  ciphertextB64Url: string;
}

/**
 * Decrypts a qCloud E2EE Share Envelope (Ephemeral X25519 + HKDF-SHA256 + AES-256-GCM) locally on device.
 * Enforces RFC 7748 §6.1 all-zero shared secret rejection and AAD delimiter injection checks.
 */
export async function openCloudShareEnvelopeJson(input: OpenShareEnvelopeInput): Promise<string> {
  const privSeed = base64UrlToBytes(input.granteePrivateSeedB64Url);
  const ephPub = base64UrlToBytes(input.ephemeralPubB64Url);
  const iv = base64UrlToBytes(input.ivB64Url);
  const tag = base64UrlToBytes(input.tagB64Url);
  const ciphertext = base64UrlToBytes(input.ciphertextB64Url);

  if (privSeed.length !== 32 || ephPub.length !== 32 || iv.length !== 12 || tag.length !== 16 || ciphertext.length === 0) {
    throw new Error('invalid_share_envelope');
  }

  const sharedSecret = x25519ScalarMult(privSeed, ephPub);
  // RFC 7748 §6.1: reject low-order ephemeral public keys producing an all-zero shared secret
  if (isAllZeroBytes(sharedSecret)) {
    throw new Error('invalid_x25519_shared_secret');
  }

  const aadStr = buildCloudShareEnvelopeAad(
    input.grantId,
    input.ownerUserId,
    input.granteeUserId,
    input.appSlug,
    input.granteeKeyVersion
  );
  const saltBytes = textEncoder.encodeInto(input.grantId);
  const infoBytes = textEncoder.encodeInto(aadStr);

  const hkdfSpec: cryptoFramework.HKDFSpec = {
    algName: 'HKDF',
    key: sharedSecret,
    salt: saltBytes,
    info: infoBytes,
    keySize: 32,
  };
  const kdf = cryptoFramework.createKdf('HKDF|SHA256|EXTRACT_AND_EXPAND');
  const cekBlob = await kdf.generateSecret(hkdfSpec);
  const cekBytes = new Uint8Array(cekBlob.data);

  const symKeyGen = cryptoFramework.createSymKeyGenerator('AES256');
  const symKey = await symKeyGen.convertKey({ data: cekBytes });
  const cipher = cryptoFramework.createCipher('AES256|GCM|PKCS7');
  const gcmParams: cryptoFramework.GcmParamsSpec = {
    algName: 'GcmParamsSpec',
    iv: { data: iv },
    aad: { data: infoBytes },
    authTag: { data: tag },
  };
  await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, symKey, gcmParams);

  let plain = new Uint8Array(0);
  const upd = await cipher.update({ data: ciphertext });
  if (upd && upd.data && upd.data.length > 0) {
    plain = concatUint8(plain, new Uint8Array(upd.data));
  }
  const fin = await cipher.doFinal(null);
  if (fin && fin.data && fin.data.length > 0) {
    plain = concatUint8(plain, new Uint8Array(fin.data));
  }
  return textDecoder.decodeToString(plain);
}
