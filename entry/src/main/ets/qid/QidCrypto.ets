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

/**
 * Offline RS256 verification of a QID entitlement_jwt against cached JWKS keys.
 * Validates RS256 signature, issuer, audience, typ, and strict exp <= nowSec check.
 */
export async function verifyRs256JwtOffline(
  jwt: string,
  jwks: QidJwk[],
  expectedIssuer: string,
  expectedAudience: string,
  expectedTyp: string = 'qid-entitlement+jwt',
  nowSec: number = Math.floor(Date.now() / 1000)
): Promise<QidVerifiedJwt | null> {
  try {
    const parts = jwt.split('.');
    if (parts.length !== 3) return null;
    const decoded = decodeJwtPayload(jwt);
    if (!decoded) return null;

    if (decoded.header.alg !== 'RS256') return null;
    if (expectedTyp.length > 0 && decoded.header.typ !== expectedTyp) return null;

    const iss = String(decoded.payload['iss'] || '');
    const aud = String(decoded.payload['aud'] || '');
    const exp = Number(decoded.payload['exp'] || 0);
    if (iss !== expectedIssuer.replace(/\/+$/, '')) return null;
    if (aud !== expectedAudience) return null;
    if (!Number.isFinite(exp) || exp <= nowSec) return null;

    const kid = String(decoded.header.kid || '');
    let matched: QidJwk | undefined = undefined;
    for (let i = 0; i < jwks.length; i++) {
      const k = jwks[i];
      if (k.kty === 'RSA' && k.n && k.e && (kid.length === 0 || k.kid === kid)) {
        matched = k;
        break;
      }
    }
    if (!matched || !matched.n || !matched.e) return null;

    const nBig = bytesToBigInt(base64UrlToBytes(matched.n));
    const eBig = bytesToBigInt(base64UrlToBytes(matched.e));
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

    const verifier = cryptoFramework.createVerify('RSA2048|PKCS1|SHA256');
    await verifier.init(pubKey);
    const signingInput = textEncoder.encodeInto(`${parts[0]}.${parts[1]}`);
    await verifier.update({ data: signingInput });
    const sigBytes = base64UrlToBytes(parts[2]);
    // Pass null because signingInput was already fed via update(); passing it again double-hashes the input.
    const valid = await verifier.verify(null, { data: sigBytes });
    if (!valid) return null;
    return decoded;
  } catch (_) {
    return null;
  }
}
