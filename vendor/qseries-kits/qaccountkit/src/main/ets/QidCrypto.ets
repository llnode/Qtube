import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';

export interface QidJwk {
  kid: string;
  kty: string;
  alg?: string;
  use?: string;
  n?: string;
  e?: string;
}

export interface QidJwtHeader {
  alg?: string;
  kid?: string;
  typ?: string;
}

export interface QidVerifiedJwt {
  header: QidJwtHeader;
  payload: Record<string, Object>;
}

const b64Helper = new util.Base64Helper();
const textEncoder = new util.TextEncoder();
const textDecoder = util.TextDecoder.create('utf-8');

export function bytesToBase64Url(bytes: Uint8Array): string {
  const std = b64Helper.encodeToStringSync(bytes);
  return std.replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '');
}

export function base64UrlToBytes(input: string): Uint8Array {
  let s = input.replace(/-/g, '+').replace(/_/g, '/');
  while (s.length % 4 !== 0) {
    s += '=';
  }
  return b64Helper.decodeSync(s);
}

export async function generateRandomBase64Url(byteLen: number = 32): Promise<string> {
  const rand = cryptoFramework.createRandom();
  const blob = await rand.generateRandom(byteLen);
  return bytesToBase64Url(blob.data);
}

export async function sha256Base64Url(plain: string): Promise<string> {
  const md = cryptoFramework.createMd('SHA256');
  const bytes = textEncoder.encodeInto(plain);
  await md.update({ data: bytes });
  const digest = await md.digest();
  return bytesToBase64Url(digest.data);
}

export function decodeJwtPayload(jwt: string): QidVerifiedJwt | null {
  try {
    const parts = jwt.split('.');
    if (parts.length !== 3) return null;
    const headerJson = textDecoder.decodeToString(base64UrlToBytes(parts[0]));
    const payloadJson = textDecoder.decodeToString(base64UrlToBytes(parts[1]));
    const header = JSON.parse(headerJson) as QidJwtHeader;
    const payload = JSON.parse(payloadJson) as Record<string, Object>;
    return { header, payload };
  } catch (_) {
    return null;
  }
}

function bytesToBigInt(bytes: Uint8Array): bigint {
  let hex = '0x';
  for (let i = 0; i < bytes.length; i++) {
    hex += bytes[i].toString(16).padStart(2, '0');
  }
  return BigInt(hex);
}

function resolveRsaVerifyAlgForModulus(nBytes: Uint8Array): string {
  let first = 0;
  while (first < nBytes.length && nBytes[first] === 0) {
    first++;
  }
  const effectiveLen = nBytes.length - first;
  if (effectiveLen <= 0) {
    return '';
  }
  let topByte = nBytes[first];
  let topBits = 0;
  while (topByte > 0) {
    topBits++;
    topByte >>= 1;
  }
  const bitLen = (effectiveLen - 1) * 8 + topBits;
  if (bitLen >= 2041 && bitLen <= 2048) {
    return 'RSA2048|PKCS1|SHA256';
  }
  if (bitLen >= 3065 && bitLen <= 3072) {
    return 'RSA3072|PKCS1|SHA256';
  }
  if (bitLen >= 4089 && bitLen <= 4096) {
    return 'RSA4096|PKCS1|SHA256';
  }
  return '';
}

function matchesJwtAudience(rawAud: Object | undefined, expectedAudience: string): boolean {
  if (!expectedAudience) {
    return false;
  }
  if (typeof rawAud === 'string') {
    return rawAud === expectedAudience;
  }
  if (Array.isArray(rawAud)) {
    const items = rawAud as Object[];
    for (let i = 0; i < items.length; i++) {
      if (typeof items[i] === 'string' && (items[i] as string) === expectedAudience) {
        return true;
      }
    }
  }
  return false;
}

/**
 * Offline RS256 verification of a QID entitlement_jwt against cached JWKS keys.
 * Validates RS256 signature (RSA2048/3072/4096 dynamically derived from JWK modulus),
 * issuer, RFC 7519 string/array audience, typ, strict exp, optional nbf (with clock skew),
 * JWK use/alg constraints, and kid matching when multiple JWKS keys exist.
 */
export async function verifyRs256JwtOffline(
  jwt: string,
  jwks: QidJwk[],
  expectedIssuer: string,
  expectedAudience: string,
  expectedTyp: string = 'qid-entitlement+jwt',
  nowSec: number = Math.floor(Date.now() / 1000),
  clockSkewSec: number = 60
): Promise<QidVerifiedJwt | null> {
  try {
    const parts = jwt.split('.');
    if (parts.length !== 3) return null;
    const decoded = decodeJwtPayload(jwt);
    if (!decoded) return null;

    if (decoded.header.alg !== 'RS256') return null;
    if (expectedTyp.length > 0 && decoded.header.typ !== expectedTyp) return null;

    const iss = String(decoded.payload['iss'] || '').replace(/\/+$/, '');
    const exp = Number(decoded.payload['exp'] || 0);
    if (iss.length === 0 || iss !== expectedIssuer.trim().replace(/\/+$/, '')) return null;
    if (!matchesJwtAudience(decoded.payload['aud'], expectedAudience)) return null;
    if (!Number.isFinite(exp) || exp <= nowSec) return null;

    const rawNbf = decoded.payload['nbf'];
    if (rawNbf !== undefined && rawNbf !== null) {
      const nbf = Number(rawNbf);
      const safeSkew = Number.isFinite(clockSkewSec) && clockSkewSec >= 0 ? clockSkewSec : 0;
      if (!Number.isFinite(nbf) || nbf > nowSec + safeSkew) {
        return null;
      }
    }

    const kid = String(decoded.header.kid || '');
    if (jwks.length > 1 && kid.length === 0) {
      return null;
    }

    let matched: QidJwk | undefined = undefined;
    for (let i = 0; i < jwks.length; i++) {
      const k = jwks[i];
      if (!k || k.kty !== 'RSA' || !k.n || !k.e) {
        continue;
      }
      if (k.use && k.use !== 'sig') {
        continue;
      }
      if (k.alg && k.alg !== 'RS256') {
        continue;
      }
      if (kid.length > 0 && k.kid !== kid) {
        continue;
      }
      matched = k;
      break;
    }
    if (!matched || !matched.n || !matched.e) return null;

    const nBytes = base64UrlToBytes(matched.n);
    const eBytes = base64UrlToBytes(matched.e);
    const verifyAlg = resolveRsaVerifyAlgForModulus(nBytes);
    if (!verifyAlg) {
      return null;
    }

    const nBig = bytesToBigInt(nBytes);
    const eBig = bytesToBigInt(eBytes);
    const pubKeySpec: cryptoFramework.RSAPubKeySpec = {
      algName: 'RSA',
      specType: cryptoFramework.AsyKeySpecType.PUBLIC_KEY_SPEC,
      params: {
        algName: 'RSA',
        specType: cryptoFramework.AsyKeySpecType.COMMON_PARAMS_SPEC,
        n: nBig,
      },
      pk: eBig,
    };
    const generator = cryptoFramework.createAsyKeyGeneratorBySpec(pubKeySpec);
    const pubKey = await generator.generatePubKey();

    const verifier = cryptoFramework.createVerify(verifyAlg);
    await verifier.init(pubKey);
    const signingInput = textEncoder.encodeInto(`${parts[0]}.${parts[1]}`);
    const sigBytes = base64UrlToBytes(parts[2]);
    // Single-shot verify (calling update() before verify(data, sig) would double-hash on HarmonyOS)
    const valid = await verifier.verify({ data: signingInput }, { data: sigBytes });
    if (!valid) return null;
    return decoded;
  } catch (_) {
    return null;
  }
}
