import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { tr } from '../i18n/UiLanguage';

export class ApiKey {
  private static alias: Uint8Array = new util.TextEncoder().encodeInto('video_link_youtube_api_key');

  static async read(): Promise<string> {
    try {
      const attributes: asset.AssetMap = new Map();
      attributes.set(asset.Tag.ALIAS, ApiKey.alias);
      attributes.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      const result = await asset.query(attributes);
      const value = result[0]?.get(asset.Tag.SECRET);
      return value instanceof Uint8Array ? util.TextDecoder.create('utf-8').decodeToString(value) : '';
    } catch (error) {
      if ((error as BusinessError).code === asset.ErrorCode.NOT_FOUND) {
        return '';
      }
      throw new Error(tr('无法读取系统密钥存储'));
    }
  }

  static async save(input: string): Promise<void> {
    const key = input.trim();
    if (!/^[A-Za-z0-9_-]{20,120}$/.test(key)) {
      throw new Error(tr('请输入有效的 Google Cloud API Key'));
    }
    const attributes: asset.AssetMap = new Map();
    attributes.set(asset.Tag.ALIAS, ApiKey.alias);
    attributes.set(asset.Tag.SECRET, new util.TextEncoder().encodeInto(key));
    attributes.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_UNLOCKED);
    attributes.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER);
    attributes.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
    try {
      await asset.add(attributes);
    } catch (_) {
      throw new Error(tr('无法保存到系统密钥存储'));
    }
  }

  static async remove(): Promise<void> {
    const attributes: asset.AssetMap = new Map();
    attributes.set(asset.Tag.ALIAS, ApiKey.alias);
    try {
      await asset.remove(attributes);
    } catch (error) {
      if ((error as BusinessError).code !== asset.ErrorCode.NOT_FOUND) {
        throw new Error(tr('无法移除 API Key'));
      }
    }
  }
}
