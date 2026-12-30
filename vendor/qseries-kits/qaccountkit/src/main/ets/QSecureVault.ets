// @qseries/qaccountkit — Unified Hardware-Backed Secure Vaults for HarmonyOS NEXT.
// Unifies:
// 1) QAssetSecretStore (@kit.AssetStoreKit) — metadata-only existence check + fail-closed deletion
//    + verbatim secret storage (never mutates secrets via .trim()).
// 2) QHuksSealedVault (@kit.UniversalKeystoreKit AES-256-GCM) — non-destructive key lookup (exact 12000011
//    + HUKS_TAG_KEY_OVERRIDE = false + racing 12000017 handling), chunked >32KB updateSession streaming,
//    mandatory abortSession on failure, and fail-closed QVaultError normalization with zero plaintext fallback.

import { asset } from '@kit.AssetStoreKit';
import { huks } from '@kit.UniversalKeystoreKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';

export const HUKS_ERR_ITEM_NOT_EXIST: number = 12000011;
export const HUKS_ERR_KEY_ALREADY_EXIST: number = 12000017;
const HUKS_CHUNK_SIZE: number = 32 * 1024;

export interface QSealedBox {
  ciphertextB64: string;
  ivB64: string;
}

export class QVaultError extends Error {
  readonly code: number;

  constructor(message: string, code: number = 0) {
    super(message);
    this.name = 'QVaultError';
    this.code = code;
  }
}

function extractErrorCode(err: Object | null | undefined): number {
  if (!err || typeof err !== 'object') {
    return 0;
  }
  const rec = err as Record<string, Object | undefined>;
  const rawCode = rec['code'];
  if (typeof rawCode === 'number' && Number.isFinite(rawCode)) {
    return rawCode;
  }
  return 0;
}

function toVaultError(err: Object | null | undefined, fallbackMessage: string): QVaultError {
  const code = extractErrorCode(err);
  if (err instanceof QVaultError) {
    return err;
  }
  if (err instanceof Error) {
    return new QVaultError(err.message || fallbackMessage, code);
  }
  if (err && typeof err === 'object') {
    const rec = err as Record<string, Object | undefined>;
    const msg = typeof rec['message'] === 'string' && (rec['message'] as string).length > 0
      ? (rec['message'] as string)
      : fallbackMessage;
    return new QVaultError(msg, code);
  }
  return new QVaultError(fallbackMessage, code);
}

function concatChunks(chunks: Uint8Array[]): Uint8Array {
  let total = 0;
  for (let i = 0; i < chunks.length; i++) {
    total += chunks[i].length;
  }
  const out = new Uint8Array(total);
  let offset = 0;
  for (let i = 0; i < chunks.length; i++) {
    out.set(chunks[i], offset);
    offset += chunks[i].length;
  }
  return out;
}

function encodeUtf8(value: string): Uint8Array {
  return new util.TextEncoder().encodeInto(value);
}

function decodeUtf8(bytes: Uint8Array): string {
  return util.TextDecoder.create('utf-8').decodeToString(bytes);
}

function normalizeAliasPrefix(rawPrefix: string): string {
  const clean = (rawPrefix || '').trim();
  if (clean.length === 0) {
    throw new Error('QAssetSecretStore aliasPrefix must not be empty');
  }
  const lastChar = clean.charAt(clean.length - 1);
  if (lastChar === '.' || lastChar === ':' || lastChar === '/' || lastChar === '_' || lastChar === '-') {
    return clean;
  }
  return `${clean}.`;
}

/**
 * Hardware-backed secret storage via HarmonyOS `@kit.AssetStoreKit`.
 * Parameterized by per-app `aliasPrefix` (e.g., `'com.cex.qast.secret.'`).
 */
export class QAssetSecretStore {
  private readonly aliasPrefix: string;

  constructor(aliasPrefix: string) {
    this.aliasPrefix = normalizeAliasPrefix(aliasPrefix);
  }

  getAliasPrefix(): string {
    return this.aliasPrefix;
  }

  buildAlias(key: string): string {
    return `${this.aliasPrefix}${key}`;
  }

  /**
   * Metadata-only existence check (`ReturnType.ATTRIBUTES`) that never decrypts secret bytes into JS heap.
   */
  hasSecret(key: string): boolean {
    if (!key) {
      return false;
    }
    try {
      const query: asset.AssetMap = new Map<asset.Tag, asset.Value>();
      query.set(asset.Tag.ALIAS, encodeUtf8(this.buildAlias(key)));
      query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ATTRIBUTES);
      const res: Array<asset.AssetMap> = asset.querySync(query);
      return Boolean(res && res.length > 0);
    } catch (_) {
      return false;
    }
  }

  getSecret(key: string): string {
    if (!key) {
      return '';
    }
    try {
      const query: asset.AssetMap = new Map<asset.Tag, asset.Value>();
      query.set(asset.Tag.ALIAS, encodeUtf8(this.buildAlias(key)));
      query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      const res: Array<asset.AssetMap> = asset.querySync(query);
      if (res && res.length > 0) {
        const secretVal = res[0].get(asset.Tag.SECRET) as Uint8Array | undefined;
        if (secretVal && secretVal.byteLength > 0) {
          return decodeUtf8(secretVal);
        }
      }
      return '';
    } catch (_) {
      return '';
    }
  }

  /**
   * Stores `value` verbatim (never mutates leading/trailing whitespace).
   * Only deletes the alias when `value.length === 0`.
   */
  setSecret(key: string, value: string, isPersistent: boolean = false): boolean {
    if (!key) {
      return false;
    }
    if (value.length === 0) {
      return this.deleteSecret(key);
    }
    try {
      const attrs: asset.AssetMap = new Map<asset.Tag, asset.Value>();
      attrs.set(asset.Tag.ALIAS, encodeUtf8(this.buildAlias(key)));
      attrs.set(asset.Tag.SECRET, encodeUtf8(value));
      attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
      attrs.set(asset.Tag.IS_PERSISTENT, isPersistent);
      attrs.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
      asset.addSync(attrs);
      return true;
    } catch (_) {
      return false;
    }
  }

  /**
   * Fail-closed deletion: returns `true` ONLY when removal succeeded or the alias did not exist
   * (`asset.ErrorCode.NOT_FOUND`), returning `false` on any real AssetStoreKit error.
   */
  deleteSecret(key: string): boolean {
    if (!key) {
      return false;
    }
    try {
      const query: asset.AssetMap = new Map<asset.Tag, asset.Value>();
      query.set(asset.Tag.ALIAS, encodeUtf8(this.buildAlias(key)));
      asset.removeSync(query);
      return true;
    } catch (err) {
      const code = extractErrorCode(err as Object);
      return code === asset.ErrorCode.NOT_FOUND;
    }
  }
}

/**
 * Hardware-backed HarmonyOS HUKS AES-256-GCM authenticated encryption vault.
 * - Parameterized per-app by `keyAlias` and `aad`.
 * - NEVER overwrites an existing master key on transient HUKS IPC/CE errors: checks exact
 *   `12000011` (`HUKS_ERR_ITEM_NOT_EXIST`), enforces `HUKS_TAG_KEY_OVERRIDE = false`, and
 *   treats racing `12000017` (`HUKS_ERR_KEY_ALREADY_EXIST`) as success.
 * - Streams payloads larger than 32 KB via `huks.updateSession()` before `huks.finishSession()`.
 * - Always calls `huks.abortSession` on failure to prevent session handle exhaustion.
 * - Fails closed with `QVaultError` and zero plaintext fallback.
 */
export class QHuksSealedVault {
  private readonly keyAlias: string;
  private readonly aad: string;
  private readonly b64: util.Base64Helper = new util.Base64Helper();
  private readonly encoder: util.TextEncoder = new util.TextEncoder();
  private readonly decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
  private keyReadyPromise: Promise<void> | null = null;

  constructor(keyAlias: string, aad: string) {
    const cleanAlias = (keyAlias || '').trim();
    const cleanAad = (aad || '').trim();
    if (!cleanAlias) {
      throw new Error('QHuksSealedVault keyAlias must not be empty');
    }
    if (!cleanAad) {
      throw new Error('QHuksSealedVault aad must not be empty');
    }
    this.keyAlias = cleanAlias;
    this.aad = cleanAad;
  }

  getKeyAlias(): string {
    return this.keyAlias;
  }

  getAad(): string {
    return this.aad;
  }

  ensureKey(): Promise<void> {
    if (!this.keyReadyPromise) {
      this.keyReadyPromise = this.initHuksKey().catch((err: Object) => {
        this.keyReadyPromise = null;
        throw toVaultError(err, 'HUKS key initialization failed');
      });
    }
    return this.keyReadyPromise;
  }

  private async initHuksKey(): Promise<void> {
    const emptyOpts: huks.HuksOptions = { properties: [] };
    let exists = false;
    try {
      exists = await huks.isKeyItemExist(this.keyAlias, emptyOpts);
    } catch (err) {
      const code = extractErrorCode(err as Object);
      // Only treat explicit ITEM_NOT_EXIST (12000011) as missing key; rethrow transient IPC/CE errors
      if (code === HUKS_ERR_ITEM_NOT_EXIST) {
        exists = false;
      } else {
        throw toVaultError(err as Object, `HUKS key check failed (code=${code})`);
      }
    }
    if (exists) {
      return;
    }

    const genProps: huks.HuksParam[] = [
      { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
      { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
      {
        tag: huks.HuksTag.HUKS_TAG_PURPOSE,
        value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT | huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT,
      },
      { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM },
      { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE },
      // Defense-in-depth: forbid overwriting any existing key under HUKS
      { tag: huks.HuksTag.HUKS_TAG_KEY_OVERRIDE, value: false },
    ];
    try {
      await huks.generateKeyItem(this.keyAlias, { properties: genProps });
    } catch (err) {
      const code = extractErrorCode(err as Object);
      if (code === HUKS_ERR_KEY_ALREADY_EXIST) {
        return;
      }
      throw toVaultError(err as Object, `HUKS key generation failed (code=${code})`);
    }
  }

  private async runChunkedSession(
    handle: number,
    props: huks.HuksParam[],
    input: Uint8Array
  ): Promise<Uint8Array> {
    if (input.length <= HUKS_CHUNK_SIZE) {
      const fin = await huks.finishSession(handle, {
        properties: props,
        inData: input,
      });
      return fin.outData ? new Uint8Array(fin.outData) : new Uint8Array(0);
    }

    const outChunks: Uint8Array[] = [];
    let offset = 0;
    while (offset + HUKS_CHUNK_SIZE < input.length) {
      const slice = input.slice(offset, offset + HUKS_CHUNK_SIZE);
      const upd = await huks.updateSession(handle, {
        properties: props,
        inData: slice,
      });
      if (upd.outData && upd.outData.length > 0) {
        outChunks.push(new Uint8Array(upd.outData));
      }
      offset += HUKS_CHUNK_SIZE;
    }
    const tail = input.slice(offset);
    const fin = await huks.finishSession(handle, {
      properties: props,
      inData: tail,
    });
    if (fin.outData && fin.outData.length > 0) {
      outChunks.push(new Uint8Array(fin.outData));
    }
    return concatChunks(outChunks);
  }

  async seal(plaintext: string): Promise<QSealedBox> {
    await this.ensureKey();
    const plainBytes = this.encoder.encodeInto(plaintext);
    let nonce: Uint8Array;
    try {
      nonce = cryptoFramework.createRandom().generateRandomSync(12).data;
    } catch (err) {
      throw toVaultError(err as Object, 'Failed to generate 12-byte GCM nonce');
    }
    if (!nonce || nonce.length !== 12) {
      throw new QVaultError('Failed to generate 12-byte GCM nonce');
    }
    const aadBytes = this.encoder.encodeInto(this.aad);

    const encProps: huks.HuksParam[] = [
      { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
      { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT },
      { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
      { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM },
      { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE },
      { tag: huks.HuksTag.HUKS_TAG_NONCE, value: nonce },
      { tag: huks.HuksTag.HUKS_TAG_ASSOCIATED_DATA, value: aadBytes },
    ];

    let session: huks.HuksSessionHandle;
    try {
      session = await huks.initSession(this.keyAlias, { properties: encProps });
    } catch (err) {
      throw toVaultError(err as Object, 'HUKS GCM seal initSession failed');
    }
    try {
      const outData = await this.runChunkedSession(session.handle, encProps, plainBytes);
      if (outData.length < 16) {
        throw new QVaultError('HUKS GCM encryption returned invalid ciphertext');
      }
      return {
        ciphertextB64: this.b64.encodeToStringSync(outData),
        ivB64: this.b64.encodeToStringSync(nonce),
      };
    } catch (err) {
      await huks.abortSession(session.handle, { properties: [] }).catch(() => {});
      throw toVaultError(err as Object, 'HUKS GCM seal failed');
    }
  }

  async unseal(ciphertextB64: string, ivB64: string): Promise<string> {
    if (!ciphertextB64 || !ivB64) {
      throw new QVaultError('Refusing to unseal record with missing ciphertext or IV');
    }
    await this.ensureKey();
    let combined: Uint8Array;
    let nonce: Uint8Array;
    try {
      combined = this.b64.decodeSync(ciphertextB64);
      nonce = this.b64.decodeSync(ivB64);
    } catch (err) {
      throw toVaultError(err as Object, 'Failed to decode base64 ciphertext or IV');
    }
    if (nonce.length !== 12 || combined.length < 16) {
      throw new QVaultError('Corrupt HUKS GCM ciphertext or nonce');
    }

    const ct = combined.slice(0, combined.length - 16);
    const aeTag = combined.slice(combined.length - 16);
    const aadBytes = this.encoder.encodeInto(this.aad);

    const decProps: huks.HuksParam[] = [
      { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
      { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT },
      { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
      { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM },
      { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE },
      { tag: huks.HuksTag.HUKS_TAG_NONCE, value: nonce },
      { tag: huks.HuksTag.HUKS_TAG_ASSOCIATED_DATA, value: aadBytes },
      { tag: huks.HuksTag.HUKS_TAG_AE_TAG, value: aeTag },
    ];

    let session: huks.HuksSessionHandle;
    try {
      session = await huks.initSession(this.keyAlias, { properties: decProps });
    } catch (err) {
      throw toVaultError(err as Object, 'HUKS GCM unseal initSession failed');
    }
    try {
      const outData = await this.runChunkedSession(session.handle, decProps, ct);
      if (outData.length === 0) {
        return '';
      }
      return this.decoder.decodeToString(outData);
    } catch (err) {
      await huks.abortSession(session.handle, { properties: [] }).catch(() => {});
      throw toVaultError(err as Object, 'HUKS GCM unseal failed');
    }
  }

  async sealJson(value: Object): Promise<QSealedBox> {
    return await this.seal(JSON.stringify(value));
  }

  async unsealJson<T>(ciphertextB64: string, ivB64: string): Promise<T> {
    const raw = await this.unseal(ciphertextB64, ivB64);
    return JSON.parse(raw) as T;
  }
}
