import { uiMaterial } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';

function detectSystemGlass(): boolean {
  if (deviceInfo.sdkApiVersion < 26) {
    return false;
  }
  try {
    return uiMaterial.isImmersiveMaterialSupported();
  } catch (_) {
    return false;
  }
}

export const HAS_SYSTEM_GLASS = detectSystemGlass();

export class SystemGlassModifier implements AttributeModifier<CommonAttribute> {
  private material?: SystemUiMaterial;
  private fallback?: ResourceColor;

  constructor(material?: SystemUiMaterial, fallback?: ResourceColor) {
    this.material = material;
    this.fallback = fallback;
  }

  applyNormalAttribute(instance: CommonAttribute): void {
    if (HAS_SYSTEM_GLASS && this.material) {
      instance.systemMaterial(this.material);
    } else if (this.fallback !== undefined) {
      instance.backgroundColor(this.fallback);
    }
  }
}
